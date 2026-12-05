import 'package:flutter/material.dart';

import '../../models/core/contract_template_model.dart';
import '../../theme/app_colors.dart';
import '../../utils/contract_article_parser.dart';
import '../../utils/dialog_helper.dart';
import '../../utils/navigation_helper.dart';
import '../../utils/responsive_helper.dart';
import '../../utils/text_layout.dart';
import '../../widgets/common/app_page_scaffold.dart';
import '../../widgets/common/notification_badge.dart';
import '../common/notification_screen.dart';
import 'contract_template_edit_screen.dart';

/// [UX-P3-03] 검수 선택이 진입 시점 baseline에서 바뀌었는지 판정한다.
///
/// dirty 판정의 입력은 오직 각 조항의 `included` 여부다 —
/// 전문 보기/접기 같은 표시 상태는 **애초에 인자로 받지 않으므로**
/// 구조적으로 dirty에 영향을 줄 수 없다.
/// 되돌려서 baseline과 같아지면 다시 clean으로 돌아온다.
///
/// 화면 State에서 쓰지만 단위 검증이 가능하도록 top-level로 둔다
/// (화면 전체는 NotificationProvider→FirestoreService 의존으로 pump 불가).
bool importSelectionChanged(
  List<ParsedArticle> articles,
  List<bool> baselineIncluded,
) {
  if (articles.length != baselineIncluded.length) return true;
  for (var i = 0; i < articles.length; i++) {
    if (articles[i].included != baselineIncluded[i]) return true;
  }
  return false;
}

/// 기존 계약서 파싱 결과 확인 화면
///
/// 파싱된 조항 목록을 표시하고, 각 조항의 포함 여부를 관리자가 선택한다.
/// [편집으로 이동] 시 선택된 조항만 [ContractTemplateEditScreen]으로 전달한다.
///
/// Returns: true (편집 화면 → 저장 완료)
class ContractImportResultScreen extends StatefulWidget {
  final String businessId;
  final String templateType;
  final ParseResult parseResult;

  const ContractImportResultScreen({
    super.key,
    required this.businessId,
    required this.templateType,
    required this.parseResult,
  });

  @override
  State<ContractImportResultScreen> createState() =>
      _ContractImportResultScreenState();
}

class _ContractImportResultScreenState
    extends State<ContractImportResultScreen> {
  late final List<ParsedArticle> _articles;

  /// [UX-P2-06] 전문이 펼쳐진 조항 index.
  ///
  /// 화면 세션에만 존재하는 순수 UI 상태다 — ParsedArticle/Firestore/parser
  /// 어디에도 저장하지 않으며 included 여부와 완전히 독립이다.
  /// 여러 조항을 동시에 펼쳐 서로 비교할 수 있도록 Set으로 둔다(아코디언 아님).
  final Set<int> _expanded = {};

  /// [UX-P3-03] 화면 진입 시점의 included 상태 스냅샷.
  ///
  /// 파서 기본값(제1~3조 제외, 나머지 포함)이 baseline이 된다.
  /// 현재 상태가 여기서 달라졌을 때만 back 시 확인을 띄운다.
  late final List<bool> _baselineIncluded;

  @override
  void initState() {
    super.initState();
    // ParsedArticle.included 는 mutable이므로 UI 토글 시 setState만 필요
    _articles = widget.parseResult.articles;
    _baselineIncluded = _articles.map((a) => a.included).toList(growable: false);
  }

  int get _includedCount => _articles.where((a) => a.included).length;

  bool get _isDirty => importSelectionChanged(_articles, _baselineIncluded);

  /// 선택 내용을 버리고 나갈지 확인.
  ///
  /// 이 화면은 저장 화면이 아니므로 "저장하지 않고 나가기"가 아니라
  /// "선택 내용이 사라진다"로 표현한다.
  /// PasteScreen과 동일한 DialogHelper.showConfirm 패턴을 재사용한다.
  Future<bool> _confirmDiscard() async {
    if (!_isDirty) return true;
    return DialogHelper.showConfirm(
      context,
      title: '가져온 내용 확인을 그만둘까요?',
      message: '선택한 조항 상태가 사라집니다.\n붙여넣은 내용은 그대로 남아 있습니다.',
      confirmText: '나가기',
      cancelText: '계속 확인',
    );
  }

  // ─── 편집으로 이동 ────────────────────────────────────────────
  Future<void> _goEdit() async {
    final selectedArticles = _articles
        .where((a) => a.included)
        .map((a) => ContractArticle(title: a.title, content: a.content))
        .toList();

    final saved = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => ContractTemplateEditScreen(
          businessId: widget.businessId,
          initialTemplateType: widget.templateType,
          initialArticles: selectedArticles,
        ),
      ),
    );
    if (saved == true && mounted) Navigator.pop(context, true);
  }

  // ─── build ────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final systemCount = widget.parseResult.systemRangeCount;
    final warnCount = widget.parseResult.likelyDuplicateCount;
    final total = widget.parseResult.totalCount;

    // [UX-P3-03] AppPageScaffold의 AppBar는 기본 BackButton(= Navigator.maybePop)을
    //   쓰므로 시스템 back과 AppBar back이 이 PopScope 하나로 함께 보호된다.
    //   Paste/Edit 화면과 동일한 구현 패턴.
    return PopScope(
      canPop: !_isDirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final nav = Navigator.of(context);
        final discard = await _confirmDiscard();
        if (!context.mounted) return;
        if (discard) nav.pop();
      },
      child: AppPageScaffold(
      title: '가져온 내용 확인',
      actions: [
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
      bottomNavigationBar: SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            ResponsiveHelper.spacing(context, 16),
            ResponsiveHelper.spacing(context, 8),
            ResponsiveHelper.spacing(context, 16),
            ResponsiveHelper.spacing(context, 16),
          ),
          child: ElevatedButton(
            onPressed: _goEdit,
            style: ElevatedButton.styleFrom(
              backgroundColor: Theme.of(context).primaryColor,
              foregroundColor: AppColors.textOnDark,
              // [DU336] 320 · 2.0 에서 두 줄 글자가 버튼 가장자리에 붙었다(가로 여백 0) — 가로 16 · 가운데 · 낱말 단위
              padding: EdgeInsets.symmetric(
                  vertical: ResponsiveHelper.spacing(context, 16),
                  horizontal: ResponsiveHelper.spacing(context, 16)),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
              elevation: 0,
            ),
            child: Text(
              TextLayout.keepWords(_includedCount > 0
                  ? '선택한 조항 $_includedCount개로 편집 시작'
                  : '빈 템플릿으로 편집 시작'),
              semanticsLabel: _includedCount > 0
                  ? '선택한 조항 $_includedCount개로 편집 시작'
                  : '빈 템플릿으로 편집 시작',
              textAlign: TextAlign.center,
              style: ResponsiveHelper.bodyStyle(context).copyWith(
                color: AppColors.textOnDark,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ),
      ),
      body: ListView(
        padding: ResponsiveHelper.listPadding(context),
        children: [
          // ─── 요약 헤더 ──────────────────────────────────────────
          _SummaryHeader(
            total: total,
            systemCount: systemCount,
            warnCount: warnCount,
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 12)),

          // ─── PII 배너 ────────────────────────────────────────────
          if (widget.parseResult.hasAnyPii) ...[
            _PiiBanner(),
            SizedBox(height: ResponsiveHelper.spacing(context, 12)),
          ],

          // ─── 편집 안내 ──────────────────────────────────────────
          // [DU336] 읽어야 하는 안내 — grey500(2.68) → textSecondary, 낱말 단위
          Text(
            TextLayout.keepWords(
                '가져올 조항을 선택하세요. 편집 화면에서 내용을 수정하거나 조항을 추가/삭제할 수 있습니다.'),
            semanticsLabel:
                '가져올 조항을 선택하세요. 편집 화면에서 내용을 수정하거나 조항을 추가/삭제할 수 있습니다.',
            style: ResponsiveHelper.smallStyle(context,
                color: AppColors.textSecondary),
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 12)),

          // ─── 조항 목록 ──────────────────────────────────────────
          ..._articles.asMap().entries.map((e) => ImportArticleCard(
                article: e.value,
                index: e.key,
                expanded: _expanded.contains(e.key),
                onToggle: () => setState(() {
                  e.value.included = !e.value.included;
                }),
                onToggleExpand: () => setState(() {
                  // include 상태는 건드리지 않는다 — 표시 전용 토글
                  if (!_expanded.remove(e.key)) _expanded.add(e.key);
                }),
              )),

          SizedBox(height: ResponsiveHelper.spacing(context, 8)),
        ],
      ),
      ),
    );
  }
}

// ─── 요약 헤더 ────────────────────────────────────────────────────

class _SummaryHeader extends StatelessWidget {
  final int total;
  final int systemCount;
  final int warnCount;

  const _SummaryHeader({
    required this.total,
    required this.systemCount,
    required this.warnCount,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 14)),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.grey200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // [DU336] 320 · 2.0 에서 제목이 48px 넘쳤다(고정 Row 안 Text) — 남은 폭 안에서 낱말 단위로 줄바꿈, 아이콘은 첫 줄
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.check_circle_outline,
                  color: AppColors.success,
                  size: ResponsiveHelper.iconSize(context, 18)),
              SizedBox(width: ResponsiveHelper.spacing(context, 8)),
              Expanded(
                child: Text(
                  TextLayout.keepWords('$total개 조항을 찾았습니다.'),
                  semanticsLabel: '$total개 조항을 찾았습니다.',
                  style: ResponsiveHelper.bodyStyle(context)
                      .copyWith(fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
          if (systemCount > 0) ...[
            SizedBox(height: ResponsiveHelper.spacing(context, 6)),
            // [DU336] info(흰 바탕 3.12) → infoDeep(공통 안내 본문, Standards 감사04), 낱말 단위, 아이콘 첫 줄
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.info_outline,
                    color: AppColors.infoDeep,
                    size: ResponsiveHelper.iconSize(context, 14)),
                SizedBox(width: ResponsiveHelper.spacing(context, 6)),
                Expanded(
                  child: Text(
                    TextLayout.keepWords('$systemCount개 항목은 ALfit이 자동 작성합니다. (제1~3조)'),
                    semanticsLabel: '$systemCount개 항목은 ALfit이 자동 작성합니다. (제1~3조)',
                    style: ResponsiveHelper.tinyStyle(context,
                        color: AppColors.infoDeep),
                  ),
                ),
              ],
            ),
          ],
          if (warnCount > 0) ...[
            SizedBox(height: ResponsiveHelper.spacing(context, 4)),
            // [DU336] warning(흰 바탕 2.16) → warningDark, 낱말 단위, 아이콘 첫 줄
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.warning_amber_outlined,
                    color: AppColors.warningDark,
                    size: ResponsiveHelper.iconSize(context, 14)),
                SizedBox(width: ResponsiveHelper.spacing(context, 6)),
                Expanded(
                  child: Text(
                    TextLayout.keepWords('$warnCount개 조항이 ALfit 자동 작성 내용과 겹칠 수 있습니다.'),
                    semanticsLabel: '$warnCount개 조항이 ALfit 자동 작성 내용과 겹칠 수 있습니다.',
                    style: ResponsiveHelper.tinyStyle(context,
                        color: AppColors.warningDark),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

// ─── PII 배너 ──────────────────────────────────────────────────────

class _PiiBanner extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 12)),
      decoration: BoxDecoration(
        color: AppColors.warningBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
            color: AppColors.warning.withValues(alpha: 0.4)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.person_search_outlined,
              size: ResponsiveHelper.iconSize(context, 16),
              color: AppColors.warningDark), // [DU336] warning(2.1:1) → warningDark
          SizedBox(width: ResponsiveHelper.spacing(context, 8)),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  TextLayout.keepWords('개인정보로 보이는 내용이 있습니다.'),
                  semanticsLabel: '개인정보로 보이는 내용이 있습니다.',
                  style: ResponsiveHelper.smallStyle(context)
                      .copyWith(
                          color: AppColors.warningDark,
                          fontWeight: FontWeight.w600),
                ),
                SizedBox(height: ResponsiveHelper.spacing(context, 2)),
                Text(
                  TextLayout.keepWords('특정 근로자의 정보가 포함되어 있다면 '
                      '템플릿 저장 전에 확인해 주세요.'),
                  semanticsLabel: '특정 근로자의 정보가 포함되어 있다면 '
                      '템플릿 저장 전에 확인해 주세요.',
                  style: ResponsiveHelper.tinyStyle(context,
                      color: AppColors.warningDark),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ─── 조항 카드 ────────────────────────────────────────────────────

/// 검수용 조항 카드.
///
/// 기본은 compact scan(본문 2줄) 상태를 유지하고, 넘치는 조항만
/// `전문 보기`로 그 자리에서 펼친다. 이 화면은 문서 reader가 아니라
/// "가져올 조항을 선별하는 검수 화면"이므로 전체 펼침을 기본으로 두지 않는다.
///
/// 테스트에서 화면 전체(Provider 의존)를 띄우지 않고 카드만 검증할 수 있도록
/// public으로 노출한다.
class ImportArticleCard extends StatelessWidget {
  final ParsedArticle article;
  final int index;

  /// 전문 펼침 여부 — 표시 전용. include 여부와 독립.
  final bool expanded;

  /// 포함/제외 토글 (카드 본체 탭)
  final VoidCallback onToggle;

  /// 전문 보기/접기 토글 — include 상태를 바꾸지 않는다.
  final VoidCallback onToggleExpand;

  const ImportArticleCard({
    super.key,
    required this.article,
    required this.index,
    required this.expanded,
    required this.onToggle,
    required this.onToggleExpand,
  });

  /// 제외된 조항도 펼쳤을 때는 본문이 읽혀야 한다 —
  /// 카드/칩은 muted로 두되 본문 텍스트는 가독 수준을 유지한다.
  // [DU336] 읽어야 하는 본문 — grey500(2.68) → textSecondary, 제외 grey400(1.88) → textTertiary(5.25, 여전히 한 단계 옅다)
  Color _contentColor() =>
      (article.included || expanded) ? AppColors.textSecondary : AppColors.textTertiary;

  Widget _buildContent(BuildContext context) {
    final style = ResponsiveHelper.tinyStyle(context, color: _contentColor());
    // [DU336] 본문 낱말 단위(줄바꿈 · 원문 그대로, 낭독은 원문). 2줄 넘침 판정도 **화면에 그리는 같은 문자열**로 잰다.
    final shown = TextLayout.phrases(article.content);

    // 펼친 상태: 전문 + [접기]. overflow 계산 불필요.
    if (expanded) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(shown, semanticsLabel: article.content, style: style),
          _ExpandControl(expanded: true, onTap: onToggleExpand),
        ],
      );
    }

    // 접힌 상태: 실제 레이아웃 기준으로 2줄을 넘치는지 판정한다.
    // 문자 수 같은 임의 기준을 쓰지 않는다.
    return LayoutBuilder(
      builder: (ctx, constraints) {
        final painter = TextPainter(
          text: TextSpan(text: shown, style: style),
          maxLines: 2,
          textDirection: Directionality.of(ctx),
          textScaler: MediaQuery.textScalerOf(ctx),
        )..layout(maxWidth: constraints.maxWidth);
        final overflows = painter.didExceedMaxLines;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              shown,
              semanticsLabel: article.content,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: style,
            ),
            // 2줄 안에 다 보이면 컨트롤을 띄우지 않는다.
            // [DU336] 컨트롤이 48 높이라 위아래 여백을 품는다 — 앞의 6 간격은 뺐다.
            if (overflows) _ExpandControl(expanded: false, onTap: onToggleExpand),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final isSystem = article.isExactSystemRange;
    final isWarn = article.isLikelyDuplicate && !isSystem;

    Color borderColor = AppColors.grey200;
    Color bgColor = AppColors.surface;
    if (isSystem && article.included) {
      borderColor = AppColors.info.withValues(alpha: 0.5);
      bgColor = AppColors.infoBg.withValues(alpha: 0.5);
    } else if (!article.included) {
      bgColor = AppColors.grey100;
      borderColor = AppColors.grey200;
    }

    return GestureDetector(
      onTap: onToggle,
      child: Container(
        margin: EdgeInsets.only(
            bottom: ResponsiveHelper.spacing(context, 10)),
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: article.included
                ? (isSystem
                    ? AppColors.info.withValues(alpha: 0.4)
                    : Theme.of(context).primaryColor.withValues(alpha: 0.3))
                : borderColor,
          ),
        ),
        child: Padding(
          padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 14)),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 체크박스
              Icon(
                article.included
                    ? Icons.check_box_outlined
                    : Icons.check_box_outline_blank,
                color: article.included
                    ? Theme.of(context).primaryColor
                    : AppColors.grey600, // [DU336] grey400(1.88) → grey600
                size: ResponsiveHelper.iconSize(context, 22),
              ),
              SizedBox(width: ResponsiveHelper.spacing(context, 12)),

              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // 제목
                    // [DU336] 제목 낱말 단위('제4조 (연장·야간 / 근로 수당)'), 제외 grey400(1.88) → textTertiary
                    Text(
                      TextLayout.keepWords(article.title.isEmpty
                          ? '(제목 없음)'
                          : article.title),
                      semanticsLabel: article.title.isEmpty
                          ? '(제목 없음)'
                          : article.title,
                      style: ResponsiveHelper.bodyStyle(context).copyWith(
                        fontWeight: FontWeight.w600,
                        color: article.included
                            ? null
                            : AppColors.textTertiary,
                      ),
                    ),

                    // 내용 — 기본 2줄, 넘칠 때만 [전문 보기] 제공
                    if (article.content.isNotEmpty) ...[
                      SizedBox(height: ResponsiveHelper.spacing(context, 4)),
                      _buildContent(context),
                    ],

                    // 경고 뱃지
                    if (isSystem) ...[
                      SizedBox(height: ResponsiveHelper.spacing(context, 8)),
                      _WarningChip(
                        icon: Icons.info_outline,
                        color: AppColors.infoDeep, // [DU336] info(infoBg 위 2.8) → infoDeep
                        bgColor: AppColors.infoBg,
                        label: 'ALfit에서 자동 작성되는 항목과 겹칩니다.',
                      ),
                      SizedBox(height: ResponsiveHelper.spacing(context, 4)),
                      Text(
                        TextLayout.keepWords(
                            '계약 당사자, 근무조건, 임금은 공고·지원서 정보를 이용해 자동 작성됩니다.'),
                        semanticsLabel:
                            '계약 당사자, 근무조건, 임금은 공고·지원서 정보를 이용해 자동 작성됩니다.',
                        style: ResponsiveHelper.tinyStyle(context,
                            color: AppColors.textSecondary), // [DU336] grey500 → textSecondary
                      ),
                    ] else if (isWarn) ...[
                      SizedBox(height: ResponsiveHelper.spacing(context, 8)),
                      _WarningChip(
                        icon: Icons.warning_amber_outlined,
                        color: AppColors.warningDark, // [DU336] warning(2.0) → warningDark
                        bgColor: AppColors.warningBg,
                        label: 'ALfit에서 자동 작성되는 근로조건과 내용이 겹칠 수 있습니다.',
                      ),
                    ],

                    if (article.hasPii) ...[
                      SizedBox(height: ResponsiveHelper.spacing(context, 6)),
                      // [DU336] 빨강(흰 바탕 4.23) → 위 개인정보 배너와 같은 경고 톤. 확인 요청이지 손실 행동이 아니다
                      _WarningChip(
                        icon: Icons.person_outlined,
                        color: AppColors.warningDark,
                        bgColor: AppColors.warningBg,
                        label: '개인정보가 있을 수 있습니다. 저장 전 확인해 주세요.',
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ─── 전문 보기 / 접기 컨트롤 ──────────────────────────────────────

/// 카드 본체 탭(포함/제외)과 분리된 펼침 컨트롤.
///
/// 중첩 GestureDetector에서는 안쪽이 탭 arena를 가져가므로
/// 이 영역을 눌러도 include/exclude가 바뀌지 않는다.
class _ExpandControl extends StatelessWidget {
  final bool expanded;
  final VoidCallback onTap;

  const _ExpandControl({required this.expanded, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).primaryColor;
    return Semantics(
      button: true,
      expanded: expanded,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        // [DU336] 탭 영역 — 세로 여백 4(W 실측 24.2 · B 40.8) → 최소 높이 48. 글자 · 아이콘 크기 그대로, 가운데 정렬
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                expanded ? '접기' : '전문 보기',
                style: ResponsiveHelper.tinyStyle(context, color: color)
                    .copyWith(fontWeight: FontWeight.w600),
              ),
              SizedBox(width: ResponsiveHelper.spacing(context, 2)),
              Icon(
                expanded ? Icons.expand_less : Icons.expand_more,
                size: ResponsiveHelper.iconSize(context, 14),
                color: color,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ─── 경고 chip ────────────────────────────────────────────────────

class _WarningChip extends StatelessWidget {
  final IconData icon;
  final Color color;
  final Color bgColor;
  final String label;

  const _WarningChip({
    required this.icon,
    required this.color,
    required this.bgColor,
    required this.label,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 8),
        vertical: ResponsiveHelper.spacing(context, 4),
      ),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start, // [DU336] 여러 줄일 때 아이콘은 첫 줄
        children: [
          Icon(icon,
              size: ResponsiveHelper.iconSize(context, 12),
              color: color),
          SizedBox(width: ResponsiveHelper.spacing(context, 4)),
          Flexible(
            child: Text(
              TextLayout.keepWords(label),
              semanticsLabel: label,
              style: ResponsiveHelper.tinyStyle(context, color: color),
            ),
          ),
        ],
      ),
    );
  }
}
