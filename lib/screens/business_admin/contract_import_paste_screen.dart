import 'package:flutter/material.dart';

import '../../theme/app_colors.dart';
import '../../utils/contract_article_parser.dart';
import '../../utils/dialog_helper.dart';
import '../../utils/navigation_helper.dart';
import '../../utils/responsive_helper.dart';
import '../../utils/text_layout.dart';
import '../../widgets/common/app_page_scaffold.dart';
import '../../widgets/common/notification_badge.dart';
import '../common/notification_screen.dart';
import 'contract_import_result_screen.dart';

/// 기존 계약서 텍스트 붙여넣기 화면
///
/// 사용자가 한글/Word/PDF에서 복사한 계약서 본문을 붙여넣고
/// [조항으로 나누기]를 누르면 [ContractImportResultScreen]으로 이동한다.
///
/// Returns: true (결과 화면 → 편집 화면 → 저장 완료)
class ContractImportPasteScreen extends StatefulWidget {
  final String businessId;
  final String templateType;

  const ContractImportPasteScreen({
    super.key,
    required this.businessId,
    required this.templateType,
  });

  @override
  State<ContractImportPasteScreen> createState() =>
      _ContractImportPasteScreenState();
}

class _ContractImportPasteScreenState
    extends State<ContractImportPasteScreen> {
  static const String _kGuide = '한글, Word, PDF에서 계약서 내용을 복사한 후 아래에 붙여넣어 주세요.\n'
      '제N조 형식의 조항 구분이 있으면 자동으로 나눠집니다.';
  static const String _kHint = '여기에 계약서 내용을 붙여넣어 주세요.\n\n'
      '예)\n제1조 (근로계약 당사자)\n'
      '...\n\n제4조 (보안)\n현장 내 사진 촬영을 금지한다.';
  static const String _kPii = '특정 근로자의 개인정보가 포함되어 있다면 '
      '템플릿 저장 전 삭제하거나 수정해 주세요.';
  final _ctrl = TextEditingController();
  bool _hasText = false;

  @override
  void initState() {
    super.initState();
    _ctrl.addListener(() {
      final v = _ctrl.text.isNotEmpty;
      if (v != _hasText) setState(() => _hasText = v);
    });
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  // ─── 뒤로 나가기 안전 확인 ────────────────────────────────────
  Future<bool> _confirmExit() async {
    if (!_hasText) return true;
    final ok = await DialogHelper.showConfirm(
      context,
      title: '나가시겠어요?',
      message: '입력한 내용이 사라집니다.',
      confirmText: '나가기',
      cancelText: '계속 편집',
    );
    return ok;
  }

  // ─── 조항 분석 실행 ────────────────────────────────────────────
  Future<void> _parse() async {
    final text = _ctrl.text;
    if (text.isEmpty) return;

    final result = ArticleParser.parse(text);

    if (!mounted) return;

    // 0개: 폴백 UX
    if (result.isEmpty) {
      await _showParseFailureSheet(text);
      return;
    }

    // 결과 화면으로 이동
    final saved = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => ContractImportResultScreen(
          businessId: widget.businessId,
          templateType: widget.templateType,
          parseResult: result,
        ),
      ),
    );
    if (saved == true && mounted) Navigator.pop(context, true);
  }

  // ─── 0개 fallback 시트 ────────────────────────────────────────
  Future<void> _showParseFailureSheet(String text) async {
    // [R7-P4.4E.6A] isScrollControlled 를 주지 않으면 바텀시트 최대 높이가
    //   화면 높이의 9/16 으로 잠긴다. 이 시트 본문은 ~356px 를 요구하므로
    //   화면 높이 640 이하 기기(9/16 = 360)에서 그대로 넘쳤다 — 실측 36~49px.
    //   본문에도 스크롤을 줘서 배율을 올린 경우까지 받는다.
    final choice = await DialogHelper.showSheet<String>(
      context,
      isScrollControlled: true,
      builder: (ctx) => _ParseFailureSheet(hasText: text.isNotEmpty),
    );
    if (!mounted) return;
    switch (choice) {
      case 'whole':
        // 전체를 하나의 조항으로 강제 생성
        final singleResult = ParseResult(
          articles: [
            ParsedArticle(
              title: '(제목을 입력해주세요)',
              content: text.trim(),
              articleNumber: -1,
              warnings: const {},
              included: true,
            ),
          ],
          hasAnyPii: false,
        );
        final saved = await Navigator.push<bool>(
          context,
          MaterialPageRoute(
            builder: (_) => ContractImportResultScreen(
              businessId: widget.businessId,
              templateType: widget.templateType,
              parseResult: singleResult,
            ),
          ),
        );
        if (saved == true && mounted) Navigator.pop(context, true);
        break;
      case 'clear':
        _ctrl.clear();
        break;
      // null (dismiss): 아무것도 안 함
    }
  }

  // ─── build ────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_hasText,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final nav = Navigator.of(context);
        if (await _confirmExit() && context.mounted) nav.pop();
      },
      child: AppPageScaffold(
        title: '기존 계약서로 시작',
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
              onPressed: _hasText ? _parse : null,
              style: ElevatedButton.styleFrom(
                backgroundColor: Theme.of(context).primaryColor,
                disabledBackgroundColor: AppColors.grey200,
                foregroundColor: AppColors.textOnDark,
                padding: EdgeInsets.symmetric(
                    vertical: ResponsiveHelper.spacing(context, 16)),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
                elevation: 0,
              ),
              child: Text(
                '조항으로 나누기',
                style: ResponsiveHelper.bodyStyle(context).copyWith(
                  color: _hasText ? AppColors.textOnDark : AppColors.textSecondary, // [DU337] 비활성 글자 grey400(1.62) → textSecondary
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ),
        ),
        body: ListView(
          padding: ResponsiveHelper.listPadding(context),
          children: [
            // ─── 안내 ────────────────────────────────────────────
            // [DU337] 제목 · 안내 낱말 단위(원문은 낭독용), 안내 grey500(2.50) → textSecondary
            Text(
              TextLayout.keepWords('계약서 내용 붙여넣기'),
              semanticsLabel: '계약서 내용 붙여넣기',
              style: ResponsiveHelper.subtitleStyle(context)
                  .copyWith(fontWeight: FontWeight.bold),
            ),
            SizedBox(height: ResponsiveHelper.spacing(context, 6)),
            Text(
              TextLayout.phrases(_kGuide),
              semanticsLabel: _kGuide,
              style: ResponsiveHelper.smallStyle(context,
                  color: AppColors.textSecondary),
            ),
            SizedBox(height: ResponsiveHelper.spacing(context, 16)),

            // ─── 입력창 ──────────────────────────────────────────
            Container(
              constraints: const BoxConstraints(minHeight: 320),
              decoration: BoxDecoration(
                color: AppColors.surface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppColors.grey200),
              ),
              padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 14)),
              child: TextField(
                controller: _ctrl,
                maxLines: null,
                keyboardType: TextInputType.multiline,
                // [DU343] 계약서 본문 붙여넣기 칸 — 자동 완성 대상이 아니다. 의도적으로 autofill 을 끈다(기본 [] 는 켜짐).
                //   DU337 의 hint 위젯(낱말 조판)은 hintText 를 비우므로, autofill 설정에 원문 힌트를 넘기는 경로도 함께 없앤다.
                autofillHints: null,
                style: ResponsiveHelper.smallStyle(context),
                // [DU337] 예시 글 grey400(1.88) → textTertiary, 낱말 단위. hintText 가 그리던 것과 같은 Text 를
                //   hint 위젯으로 준다(InputDecorator 가 hintText 를 Text 로 바꿔 그린다) — 낭독 이름은 원문.
                decoration: InputDecoration(
                  hint: Text(
                    TextLayout.phrases(_kHint),
                    semanticsLabel: _kHint,
                    style: ResponsiveHelper.smallStyle(context,
                        color: AppColors.textTertiary),
                  ),
                  border: InputBorder.none,
                  isDense: true,
                  contentPadding: EdgeInsets.zero,
                ),
              ),
            ),
            SizedBox(height: ResponsiveHelper.spacing(context, 12)),

            // ─── PII 주의 안내 ────────────────────────────────────
            Container(
              padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 12)),
              decoration: BoxDecoration(
                color: AppColors.infoBg,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                    color: AppColors.info.withValues(alpha: 0.3)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // [DU337] infoDark(infoBg 위 4.03) → infoDeep(공통 안내 본문, Standards 감사04), 낱말 단위
                  Icon(Icons.info_outline,
                      size: ResponsiveHelper.iconSize(context, 16),
                      color: AppColors.infoDeep),
                  SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                  Expanded(
                    child: Text(
                      TextLayout.keepWords(_kPii),
                      semanticsLabel: _kPii,
                      style: ResponsiveHelper.tinyStyle(context,
                          color: AppColors.infoDeep),
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(height: ResponsiveHelper.spacing(context, 8)),
          ],
        ),
      ),
    );
  }
}

// ─── 0개 fallback 바텀시트 ────────────────────────────────────────

class _ParseFailureSheet extends StatelessWidget {
  final bool hasText;
  const _ParseFailureSheet({required this.hasText});

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      // [R7-P4.4E.6A] 본문이 세로로 들어가지 않으면 잘리는 대신 스크롤된다.
      //   버튼 세 개가 모두 CTA 이므로 어느 것도 화면 밖에 남겨둘 수 없다.
      child: SingleChildScrollView(
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            ResponsiveHelper.spacing(context, 20),
            ResponsiveHelper.spacing(context, 20),
            ResponsiveHelper.spacing(context, 20),
            ResponsiveHelper.spacing(context, 16),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
            // 드래그 핸들
            Center(
              child: Container(
                width: 36,
                height: 4,
                margin: EdgeInsets.only(
                    bottom: ResponsiveHelper.spacing(context, 16)),
                decoration: BoxDecoration(
                  color: AppColors.grey300,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),

            // [DU337] 아이콘 grey400(1.88) → grey600, 제목 · 설명 낱말 단위, 설명 grey500(2.68) → textSecondary
            Icon(Icons.search_off_outlined,
                size: 40, color: AppColors.grey600),
            SizedBox(height: ResponsiveHelper.spacing(context, 12)),
            Text(
              TextLayout.keepWords('자동으로 조항을 나누지 못했습니다.'),
              semanticsLabel: '자동으로 조항을 나누지 못했습니다.',
              style: ResponsiveHelper.subtitleStyle(context)
                  .copyWith(fontWeight: FontWeight.bold),
            ),
            SizedBox(height: ResponsiveHelper.spacing(context, 6)),
            Text(
              TextLayout.phrases('"제N조" 형식의 조항 구분이 없거나,\n'
                  '계약서가 아닌 다른 텍스트인 경우 자동 나누기가 어렵습니다.'),
              semanticsLabel: '"제N조" 형식의 조항 구분이 없거나,\n'
                  '계약서가 아닌 다른 텍스트인 경우 자동 나누기가 어렵습니다.',
              style: ResponsiveHelper.smallStyle(context,
                  color: AppColors.textSecondary),
            ),
            SizedBox(height: ResponsiveHelper.spacing(context, 20)),

            // 전체 1개 조항으로 가져오기
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: hasText
                    ? () => Navigator.pop(context, 'whole')
                    : null,
                style: ElevatedButton.styleFrom(
                  backgroundColor: Theme.of(context).primaryColor,
                  foregroundColor: AppColors.textOnDark,
                  padding: EdgeInsets.symmetric(
                      vertical: ResponsiveHelper.spacing(context, 14)),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10)),
                  elevation: 0,
                ),
                // [DU337] 320 · 2.0 '조 / 항' — 낱말 단위 · 가운데
                child: Text(
                  TextLayout.keepWords('전체 내용을 하나의 조항으로 가져오기'),
                  semanticsLabel: '전체 내용을 하나의 조항으로 가져오기',
                  textAlign: TextAlign.center,
                  style: ResponsiveHelper.bodyStyle(context)
                      .copyWith(color: AppColors.textOnDark),
                ),
              ),
            ),
            SizedBox(height: ResponsiveHelper.spacing(context, 8)),

            // 다시 붙여넣기
            SizedBox(
              width: double.infinity,
              child: OutlinedButton(
                onPressed: () => Navigator.pop(context, 'clear'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppColors.grey600,
                  side: const BorderSide(color: AppColors.grey300),
                  padding: EdgeInsets.symmetric(
                      vertical: ResponsiveHelper.spacing(context, 14)),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10)),
                ),
                child: Text(
                  '다시 붙여넣기',
                  style: ResponsiveHelper.bodyStyle(context),
                ),
              ),
            ),
            SizedBox(height: ResponsiveHelper.spacing(context, 8)),

            // 이 버튼은 시트만 닫고 붙여넣은 원문은 그대로 남긴다.
            //   '취소'는 "가져오기 전체 취소"로 읽혀 실제 동작과 어긋났다.
            Center(
              child: TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(
                  '돌아가서 수정하기',
                  style: ResponsiveHelper.bodyStyle(context,
                      color: AppColors.textSecondary), // [DU337] grey500(2.68) → textSecondary
                ),
              ),
            ),
            ],
          ),
        ),
      ),
    );
  }
}
