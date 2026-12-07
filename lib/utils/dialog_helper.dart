import 'dart:math' show max;

import 'package:flutter/material.dart';
import 'responsive_helper.dart';
import 'text_layout.dart';
import 'toast_helper.dart';
import '../theme/app_colors.dart';
import '../widgets/dialogs/batch_failure_list.dart';
import '../widgets/dialogs/styled_dialog.dart';
import '../widgets/common/loading_widget.dart';

/// 바텀시트 닫힘 시 포커스 안전 해제 — barrier 터치/뒤로가기 모두 대응
///
/// deactivate()에서 unfocus를 먼저 수행하여 FocusNode-disposed 크래시를 방지한다.
/// (PopScope.onPopInvokedWithResult의 didPop=true 경우 if(!didPop) 조건으로
///  unfocus가 건너뛰어지는 문제의 근본 해결)
class _SheetFocusSafeArea extends StatefulWidget {
  final Widget child;
  const _SheetFocusSafeArea({required this.child});

  @override
  State<_SheetFocusSafeArea> createState() => _SheetFocusSafeAreaState();
}

class _SheetFocusSafeAreaState extends State<_SheetFocusSafeArea> {
  @override
  void deactivate() {
    // FocusScope.of(context) 사용 금지 — deactivate 시점에 FocusScope InheritedElement가
    // 먼저 unmount되면 _dependents assertion('_dependents.isEmpty') 크래시 발생.
    // FocusManager.instance로 직접 접근하면 InheritedWidget 탐색 없이 안전하게 해제됨.
    FocusManager.instance.primaryFocus?.unfocus();
    super.deactivate();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// [DU1 구현49 F48-1] 공용 확인창 행동 — 셸이 **역할(주/보조)과 원문 label** 을 알아야
///   좁은 폭·큰 글자에서 세로 배치(주 행동 위)와 단어 묶기를 고를 수 있다.
///   `_confirmBtn`/`_cancelBtn` 만 만든다. showCustom 의 임의 actions 는 이 타입이 아니므로 기존 가로 배치 그대로다.
class _DialogAction extends StatelessWidget {
  final String label;
  final bool primary;
  final Widget Function(String shown) builder;
  const _DialogAction({required this.label, required this.primary, required this.builder});

  @override
  Widget build(BuildContext context) => builder(label);
}

/// 공통 다이얼로그 헬퍼
class DialogHelper {
  /// [DU1 구현49 F48-1] 글이 [maxWidth] 안에 한 줄(각 `\n` 줄)로 들어가는가 — 실제 배율·글꼴로 잰다.
  ///   [DU284 FL1·FL2] Text 가 그리는 것과 같은 기준으로 잰다 — 둘레 기본 글자(DefaultTextStyle: 확인창 안은 테마
  ///   bodyMedium, letterSpacing 0.25)를 병합하고 locale 을 넘긴다. 둘이 빠져 그린 폭보다 최대 26px 좁게 쟀다(시험 실측).
  static bool _fitsLine(BuildContext context, String text, TextStyle style, double maxWidth) {
    final eff = style.inherit ? DefaultTextStyle.of(context).style.merge(style) : style;
    final tp = TextPainter(
      text: TextSpan(text: text, style: eff),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
    )..layout();
    final w = tp.width;
    tp.dispose();
    return w <= maxWidth;
  }

  /// 들어가면 원문 그대로, 안 들어갈 때만 단어 단위로 묶는다(음절 끊김 방지). 표시 문자열이 바뀌면
  ///   접근성 이름은 제어문자 없는 원문으로 남긴다.
  static Widget _wordSafeText(BuildContext context, String text, TextStyle style, double maxWidth,
      {TextAlign? textAlign, bool allowKeep = true}) {
    final keep = allowKeep && !_fitsLine(context, text, style, maxWidth);
    if (!keep) return Text(text, style: style, textAlign: textAlign);
    return Semantics(
      label: text,
      child: ExcludeSemantics(child: Text(TextLayout.keepWords(text), style: style, textAlign: textAlign)),
    );
  }

  static TextStyle _titleStyle(BuildContext context) => ResponsiveHelper.subtitleStyle(context).copyWith(
        fontWeight: FontWeight.bold,
        // [DU629b · 판정207 §4 · H1] 창 제목 textPrimary · 취소 글 textSecondary · 취소 선 border — 하드코딩 회청(#111827 · #4B5563 · #E5E7EB) → 앱 중립 토큰(StyledDialog 와 같은 값).
        color: AppColors.textPrimary,
      );
  static TextStyle _cancelStyle(BuildContext context) => ResponsiveHelper.bodyStyle(context).copyWith(
        color: AppColors.textSecondary,
        fontWeight: FontWeight.w600,
      );
  static TextStyle _confirmStyle(BuildContext context) => ResponsiveHelper.bodyStyle(context).copyWith(
        color: AppColors.textOnDark,
        fontWeight: FontWeight.bold,
      );

  /// 확인 다이얼로그 (예/아니오)
  /// 
  /// 사용 예:
  /// ```dart
  /// final confirmed = await DialogHelper.showConfirm(
  ///   context,
  ///   title: '삭제',
  ///   message: '정말 삭제하시겠습니까?',
  ///   confirmText: '삭제',
  ///   confirmColor: AppColors.error,
  /// );
  /// if (confirmed) { ... }
  /// ```
  static Future<bool> showConfirm(
    BuildContext context, {
    required String title,
    required String message,
    String confirmText = '확인',
    String cancelText = '취소',
    Color? confirmColor,
    IconData? icon,
    Color? iconColor,
  }) async {
    final theme = Theme.of(context);

    // [DU309 Standards §9.1·§12.2] 의미색은 머리 아이콘에만, 확인 버튼은 행동 결과로 — showAlert(DU299 AC1)와 같은 원칙.
    //   예전에는 아이콘 색(iconColor)만 넘긴 호출도 버튼이 그 색으로 칠해졌다(경고 아이콘 → 주황 `설정으로 이동`).
    //   아이콘 = iconColor ?? confirmColor ?? brand(두 색 지정 시 iconColor 우선으로 변경), 버튼 = confirmColor ?? brand.
    //   손실·책임 실행은 호출부가 confirmColor 로 명시한다(errorDark 등).
    final iconAccent = iconColor ?? confirmColor ?? theme.primaryColor;
    final buttonColor = confirmColor ?? theme.primaryColor;

    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => _buildDialog(
        dialogContext,
        title: title,
        icon: icon ?? Icons.help_outline,
        accentColor: iconAccent,
        // [DU1 구현49 F48-1] 큰 글자(배율>1.0)에서 본문이 '변/경사항'·'있습니/다' 로 음절에서 끊겼다(320·2.0) —
        //   그때 넘치는 줄만 단어 단위로 묶는다. 기본 배율은 기존 표시·문자열 그대로(일반 본문 줄바꿈).
        body: LayoutBuilder(
          builder: (c, cons) => _wordSafeText(
            c,
            message,
            ResponsiveHelper.bodyStyle(c, color: theme.textTheme.bodyMedium?.color),
            cons.maxWidth,
            // [DU285 FL3a] 기본 배율에서도 넘치는 줄만 단어 단위로 묶는다 — 360·1.0 에서 '삭제하시겠습니 | 까?'·
            //   '요청하세 | 요.' 처럼 음절에서 끊겼다(lib/ 문구 46개 중 본문 23곳). 한 줄에 들어가면 원문 그대로다.
          ),
        ),
        actions: [
          _cancelBtn(dialogContext, () => Navigator.pop(dialogContext, false), cancelText),
          _confirmBtn(dialogContext, () => Navigator.pop(dialogContext, true), confirmText, buttonColor),
        ],
      ),
    );
    return result ?? false;
  }

  /// 위험한 작업 확인 다이얼로그 (빨간색 강조)
  /// 
  /// 사용 예:
  /// ```dart
  /// final confirmed = await DialogHelper.showDangerConfirm(
  ///   context,
  ///   title: '삭제',
  ///   message: '이 작업은 되돌릴 수 없습니다.',
  /// );
  /// ```
  static Future<bool> showDangerConfirm(
    BuildContext context, {
    required String title,
    required String message,
    String confirmText = '삭제',
    String cancelText = '취소',
  }) {
    return showConfirm(
      context,
      title: title,
      message: message,
      confirmText: confirmText,
      cancelText: cancelText,
      confirmColor: AppColors.error,
      icon: Icons.warning,
      iconColor: AppColors.error,
    );
  }

  /// 알림 다이얼로그 (확인만)
  /// 
  /// 사용 예:
  /// ```dart
  /// await DialogHelper.showAlert(
  ///   context,
  ///   title: '오류',
  ///   message: '권한이 없습니다.',
  /// );
  /// ```
  static Future<void> showAlert(
    BuildContext context, {
    required String title,
    required String message,
    String buttonText = '확인',
    IconData? icon,
    Color? iconColor,
  }) {
    final theme = Theme.of(context);
    
    final accentColor = iconColor ?? theme.primaryColor;

    return showDialog(
      context: context,
      builder: (dialogContext) => _buildDialog(
        dialogContext,
        title: title,
        icon: icon ?? Icons.notifications_outlined,
        accentColor: accentColor,
        // [DU1 구현49 F48-1] showConfirm 본문과 같은 규칙 — 큰 글자에서 '위/해' 로 음절에서 끊겼다(320·2.0)
        body: LayoutBuilder(
          builder: (c, cons) => _wordSafeText(
            c,
            message,
            ResponsiveHelper.bodyStyle(c, color: theme.textTheme.bodyMedium?.color),
            cons.maxWidth,
            // [DU285 FL3a] 기본 배율에서도 넘치는 줄만 단어 단위로 묶는다 — 360·1.0 에서 '삭제하시겠습니 | 까?'·
            //   '요청하세 | 요.' 처럼 음절에서 끊겼다(lib/ 문구 46개 중 본문 23곳). 한 줄에 들어가면 원문 그대로다.
          ),
        ),
        actions: [
          // [DU299 AC1] 알림 닫기는 주 행동 — 버튼은 brand(theme.primaryColor). 의미색은 머리 아이콘(accentColor)에만(감사298·후속299)
          _confirmBtn(dialogContext, () => Navigator.pop(dialogContext), buttonText, theme.primaryColor),
        ],
      ),
    );
  }

  /// [12-07 B4] 일괄 처리 일부 실패 — 행마다 '이름 · 사유'. 급여 마감 실패 창과 같은 본문([BatchFailureList])·
  ///   경고 아이콘·확인 버튼(brand). 사유 줄은 [BatchOutcome.failedLines] 로 만든다(서버 문구 직접 붙이기 0).
  static Future<void> showBatchFailures(
    BuildContext context, {
    required String title,
    required List<String> failedLines,
    String message = '사유를 확인한 뒤 필요한 근무자만 다시 시도해 주세요.',
    String unit = '명',
  }) {
    final theme = Theme.of(context);
    return showDialog(
      context: context,
      builder: (dialogContext) => _buildDialog(
        dialogContext,
        title: title,
        icon: Icons.warning_amber_rounded,
        accentColor: AppColors.warning,
        body: BatchFailureList(
          failCount: failedLines.length,
          failedLines: failedLines,
          message: message,
          unit: unit,
        ),
        actions: [
          _confirmBtn(dialogContext, () => Navigator.pop(dialogContext), '확인', theme.primaryColor),
        ],
      ),
    );
  }

  /// 에러 알림 다이얼로그
  static Future<void> showError(
    BuildContext context, {
    String title = '오류',
    required String message,
  }) {
    return showAlert(
      context,
      title: title,
      message: message,
      icon: Icons.error_outline,
      iconColor: AppColors.error,
    );
  }

  /// 성공 알림 다이얼로그
  static Future<void> showSuccess(
    BuildContext context, {
    String title = '완료',
    required String message,
  }) {
    return showAlert(
      context,
      title: title,
      message: message,
      icon: Icons.check_circle_outline,
      iconColor: AppColors.success,
    );
  }

  /// 정보 알림 다이얼로그
  static Future<void> showInfo(
    BuildContext context, {
    String title = '안내',
    required String message,
  }) {
    return showAlert(
      context,
      title: title,
      message: message,
      icon: Icons.info_outline,
      // [DU642 · 판정258 Q-B1] 일반 안내 머리 아이콘 = 중립 textSecondary(제목 · 본문 역할 그대로). 실제 주의/오류 머리는 showError · warning 경로가 그대로 맡는다.
      iconColor: AppColors.textSecondary,
    );
  }

  /// 로딩 다이얼로그 표시
  /// 
  /// 사용 예:
  /// ```dart
  /// DialogHelper.showLoading(context, message: '처리 중...');
  /// // 작업 수행
  /// Navigator.pop(context); // 닫기
  /// ```
  static void showLoading(
    BuildContext context, {
    String message = '처리 중...',
  }) {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => PopScope(
        canPop: false,
        child: Center(
          child: Card(
            // [DU642 · B03] 처리 중 창 면 = 흰 면 토큰(전역 덮개 면과 같은 AppColors.surface) — 테마 Card 색에 기대지 않는다.
            color: AppColors.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(ResponsiveHelper.spacing(dialogContext, 16)),
            ),
            child: Padding(
              padding: ResponsiveHelper.cardPadding(dialogContext),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const LoadingWidget(),
                  SizedBox(height: ResponsiveHelper.spacing(dialogContext, 16)),
                  // [DU642 · B03 · BL148] 메시지 — 낱말 단위 줄바꿈 · 가운데 정렬 · 보조 글 토큰(전역 덮개 글과 같은 양식).
                  Text(
                    TextLayout.keepWords(message),
                    textAlign: TextAlign.center,
                    style: ResponsiveHelper.bodyStyle(dialogContext, color: AppColors.textSecondary),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 선택 다이얼로그 (여러 옵션 중 선택)
  /// 
  /// 사용 예:
  /// ```dart
  /// final selected = await DialogHelper.showOptions<String>(
  ///   context,
  ///   title: '정렬',
  ///   options: ['최신순', '오래된순', '이름순'],
  /// );
  /// if (selected != null) { ... }
  /// ```
  static Future<T?> showOptions<T>(
    BuildContext context, {
    required String title,
    required List<T> options,
    String Function(T)? optionLabel,
  }) {
    final theme = Theme.of(context);

    return showDialog<T>(
      context: context,
      builder: (dialogContext) => _buildDialog(
        dialogContext,
        title: title,
        icon: Icons.list_outlined,
        accentColor: theme.primaryColor,
        body: Column(
          mainAxisSize: MainAxisSize.min,
          children: options.map((option) {
            final label = optionLabel?.call(option) ?? option.toString();
            return InkWell(
              onTap: () => Navigator.pop(dialogContext, option),
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: ResponsiveHelper.spacing(dialogContext, 4),
                  vertical: ResponsiveHelper.spacing(dialogContext, 12),
                ),
                child: Row(
                  children: [
                    Icon(Icons.chevron_right,
                        size: ResponsiveHelper.iconSize(dialogContext, 18),
                        color: theme.primaryColor),
                    SizedBox(width: ResponsiveHelper.spacing(dialogContext, 8)),
                    Expanded(
                      child: Text(label, style: ResponsiveHelper.bodyStyle(dialogContext)),
                    ),
                  ],
                ),
              ),
            );
          }).toList(),
        ),
        actions: [
          _cancelBtn(dialogContext, () => Navigator.pop(dialogContext), '취소'),
        ],
      ),
    );
  }

  /// 커스텀 콘텐츠 다이얼로그
  /// 
  /// 사용 예:
  /// ```dart
  /// await DialogHelper.showCustom(
  ///   context,
  ///   title: '상세 정보',
  ///   content: MyCustomWidget(),
  /// );
  /// ```
  static Future<T?> showCustom<T>(
    BuildContext context, {
    String? title,
    required Widget content,
    List<Widget>? actions,
    bool barrierDismissible = false,
    IconData? icon,
    Color? iconColor,
  }) {
    final theme = Theme.of(context);
    
    return showDialog<T>(
      context: context,
      barrierDismissible: barrierDismissible,
      builder: (dialogContext) {
        if (title != null) {
          return _buildDialog(
            dialogContext,
            title: title,
            icon: icon ?? Icons.info_outline,
            accentColor: iconColor ?? theme.primaryColor,
            body: content,
            actions: actions ?? [],
          );
        }
        return AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(ResponsiveHelper.spacing(dialogContext, 24)),
          ),
          content: content,
          actionsPadding: EdgeInsets.all(ResponsiveHelper.spacing(dialogContext, 16)),
          actions: actions,
        );
      },
    );
  }

  /// 로그아웃 확인 다이얼로그 (자주 쓰는 패턴)
  static Future<bool> showLogoutConfirm(BuildContext context) {
    return showConfirm(
      context,
      title: '로그아웃',
      message: '로그아웃 하시겠습니까?',
      confirmText: '로그아웃',
      // [DU309] 세션 종료는 일반 행동: 버튼과 머리 아이콘은 기본 brand.
      icon: Icons.logout,
    );
  }

  /// 삭제 확인 다이얼로그 (자주 쓰는 패턴)
  static Future<bool> showDeleteConfirm(
    BuildContext context, {
    String itemName = '항목',
    String? additionalMessage,
  }) {
    final message = additionalMessage != null
        ? '$itemName을(를) 삭제하시겠습니까?\n\n$additionalMessage'
        : '$itemName을(를) 삭제하시겠습니까?';

    return showDangerConfirm(
      context,
      title: '삭제',
      message: message,
      confirmText: '삭제',
    );
  }

  /// 취소 확인 다이얼로그 (자주 쓰는 패턴)
  static Future<bool> showCancelConfirm(
    BuildContext context, {
    String title = '취소',
    String message = '정말 취소하시겠습니까?',
  }) {
    return showConfirm(
      context,
      title: title,
      message: message,
      confirmText: '취소하기',
      // [DU309] 세 소비처는 미확정 지원 철회: 버튼 brand, 주의 아이콘은 유지. 확정 취소는 별도 경로.
      icon: Icons.cancel_outlined,
      iconColor: AppColors.warning,
    );
  }

  /// [INVITE-DECLINE-COPY 10-23] 근로자의 초대 거절 확인. 확인 버튼이 `취소하기` 이면
  ///   "거절을 취소한다"로도 읽혔다 — 확인은 `초대 거절`, 창만 닫는 버튼은 `닫기`.
  static Future<bool> showDeclineInviteConfirm(BuildContext context) {
    return showConfirm(
      context,
      title: '초대 거절',
      message: '초대를 거절하시겠습니까?',
      confirmText: '초대 거절',
      cancelText: '닫기',
      // [DU629b · 판정207 §4] 초대 거절 = 기회가 사라지는 최종 거절 → 확인 채움 errorDark. 머리 warning 아이콘은 그대로(별도 허용).
      confirmColor: AppColors.errorDark,
      icon: Icons.cancel_outlined,
      iconColor: AppColors.warning,
    );
  }

  /// 공통 바텀시트 — 앱 전체 디자인 통일 전담
  ///
  /// 모든 showModalBottomSheet 호출 대신 반드시 이 함수를 사용한다.
  /// 직접 showModalBottomSheet를 호출하면 shape/useSafeArea 누락 위험이 있다.
  ///
  /// 사용 예:
  /// ```dart
  /// final result = await DialogHelper.showSheet<String>(
  ///   context,
  ///   builder: (ctx) => MySheet(),
  /// );
  /// ```
  /// [R7-P4.4E.5] `showSheet` 가 시트 **아래에 실제로 넣는 여백**.
  ///
  ///   시트 안에서 키보드를 직접 보정하려면 "바깥이 이미 얼마를 넣었는가" 를
  ///   알아야 한다. 그 값을 각자 **짐작하다가 어긋났다** — 시트는 바깥이
  ///   `viewPadding.bottom` 을 넣는다고 보고 그만큼 뺐는데, 실제로는
  ///   `max(8.0, viewPadding.bottom)` 을 넣고 있었다.
  ///
  ///   그래서 홈 인디케이터가 8dp 보다 얇은 기기에서는 그 차이만큼 시트가
  ///   더 밀렸다. 2 를 빼서 숨길 문제가 아니라 **두 곳이 같은 값을 보게**
  ///   하는 문제다 — 그래서 값을 여기 하나로 둔다.
  ///
  ///   계산 자체는 바꾸지 않았다. `useSafeArea: true` 와 이 여백이 하단
  ///   inset 을 이중으로 세는 것처럼 보여 상수로 바꿔 봤지만, 실측에서
  ///   넘침 수치가 **달라지지 않았다** — 원인이 아니다. 전 앱 시트의 여백을
  ///   근거 없이 바꾸지 않는다.
  static double sheetBottomInset(BuildContext context) =>
      max(8.0, MediaQuery.viewPaddingOf(context).bottom);

  static Future<T?> showSheet<T>(
    BuildContext context, {
    required WidgetBuilder builder,
    bool isScrollControlled = false,
    bool enableDrag = true,
    bool isDismissible = true,
    /// true: 루트 Navigator로 시트를 표시 → BottomNavigationBar까지 Dim 처리됨
    /// false(기본): 현재 Navigator → BottomNavBar는 Dim 밖에 남음
    bool useRootNavigator = false,
  }) {
    return showModalBottomSheet<T>(
      context: context,
      useRootNavigator: useRootNavigator,
      useSafeArea: true,
      isScrollControlled: isScrollControlled,
      enableDrag: enableDrag,
      isDismissible: isDismissible,
      // 모든 Sheet의 기본 배경 흰색 — 앱 디자인 시스템 통일
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        final safeBottom = sheetBottomInset(ctx);
        return PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, result) {
            if (!didPop) {
              // FocusScope.of(ctx) 금지 — InheritedWidget 탐색으로 _dependents 등록 후
              // Navigator.pop()에 의한 FocusScope unmount 시 assertion 실패
              FocusManager.instance.primaryFocus?.unfocus();
              Navigator.pop(ctx);
            }
          },
          child: _SheetFocusSafeArea(
            child: Padding(
              padding: EdgeInsets.only(bottom: safeBottom),
              child: builder(ctx),
            ),
          ),
        );
      },
    );
  }

  /// 텍스트 입력 다이얼로그
  /// 
  /// 사용 예:
  /// ```dart
  /// final reason = await DialogHelper.showTextInput(
  ///   context,
  ///   title: '거절 사유',
  ///   message: '거절 사유를 입력해주세요.',
  ///   hintText: '사유 입력',
  ///   confirmText: '거절',
  ///   confirmColor: AppColors.error,
  /// );
  /// if (reason != null) { ... }
  /// ```
  static Future<String?> showTextInput(
    BuildContext context, {
    required String title,
    String? message,
    String? hintText,
    String? initialValue,
    int maxLines = 3,
    int? maxLength,
    String confirmText = '확인',
    String cancelText = '취소',
    Color? confirmColor,
    IconData? icon,
    Color? iconColor,
    bool Function(String?)? validator,
  }) async {
    final controller = TextEditingController(text: initialValue);
    final theme = Theme.of(context);

    // [DU309] showConfirm 과 같은 분리 — 아이콘 = iconColor ?? confirmColor ?? brand, 버튼 = confirmColor ?? brand.
    final iconAccent = iconColor ?? confirmColor ?? theme.primaryColor;
    final buttonColor = confirmColor ?? theme.primaryColor;

    final result = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => _buildDialog(
        dialogContext,
        title: title,
        icon: icon ?? Icons.edit_outlined,
        accentColor: iconAccent,
        body: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (message != null) ...[
              Text(
                message,
                style: ResponsiveHelper.bodyStyle(
                  dialogContext,
                  color: theme.textTheme.bodyMedium?.color,
                ),
              ),
              SizedBox(height: ResponsiveHelper.spacing(dialogContext, 16)),
            ],
            TextField(
              controller: controller,
              maxLines: maxLines,
              maxLength: maxLength,
              style: ResponsiveHelper.bodyStyle(dialogContext),
              decoration: InputDecoration(
                hintText: hintText,
                hintStyle: ResponsiveHelper.bodyStyle(
                  dialogContext,
                  color: theme.hintColor,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(ResponsiveHelper.spacing(dialogContext, 8)),
                ),
                contentPadding: EdgeInsets.symmetric(
                  horizontal: ResponsiveHelper.spacing(dialogContext, 12),
                  vertical: ResponsiveHelper.spacing(dialogContext, 12),
                ),
              ),
              autofocus: true,
            ),
          ],
        ),
        actions: [
          _cancelBtn(dialogContext, () { FocusManager.instance.primaryFocus?.unfocus(); Navigator.pop(dialogContext); }, cancelText),
          _confirmBtn(
            dialogContext,
            () {
              final value = controller.text.trim();
              if (validator != null && !validator(value)) return;
              FocusManager.instance.primaryFocus?.unfocus();
              Navigator.pop(dialogContext, value);
            },
            confirmText,
            buttonColor,
          ),
        ],
      ),
    );

    WidgetsBinding.instance.addPostFrameCallback((_) => controller.dispose());
    return result;
  }
  /// 거절 사유 선택 다이얼로그
  /// 
  /// 미리 정의된 사유 중 선택하거나 기타(직접 입력) 가능
  static Future<String?> showRejectReasonPicker(
    BuildContext context, {
    required String title,
    String? targetName,
    String? message,
  }) =>
      _showReasonPicker(
        context,
        title: title,
        subtitle: message ?? (targetName != null ? '$targetName님의 지원을 거절합니다' : '거절 사유를 선택해주세요'),
        reasons: const ['경력/경험 부족', '일정 불가', '다른 지원자 확정', '인원 충원 완료', '서류 미비', '기타'],
        defaultCustomText: '지원해 주셔서 감사합니다. 이번에는 인연이 닿지 않았지만, 다음에 또 지원 부탁드립니다.',
        hintText: '거절 사유를 입력하세요',
        cancelText: '취소',
        confirmText: '거절',
        selectWarning: '거절 사유를 선택해주세요',
        inputWarning: '거절 사유를 입력해주세요',
      );

  /// [CONFIRM-CANCEL-COPY] 이미 **확정된 근무**를 사업장이 취소할 때의 사유 선택.
  ///   지원 거절 창을 그대로 쓰면 '거절' 버튼과 "이번에는 인연이 닿지 않았지만…" 문구가
  ///   확정 취소에 붙었다(Pixel 5 10-23). 취소 결과·권한·벌점 계약은 호출부 그대로다.
  ///   창을 닫는 버튼은 `닫기` — 같은 창에 '취소'가 두 뜻으로 있지 않게 한다.
  static Future<String?> showConfirmCancelReasonPicker(
    BuildContext context, {
    String? message,
  }) =>
      _showReasonPicker(
        context,
        title: '확정 취소',
        subtitle: message ?? '확정된 근무를 취소합니다. 취소 사유를 선택해 주세요.',
        reasons: const ['근무 일정 변경', '업무 취소·축소', '인원 조정', '근무자 요청', '기타'],
        defaultCustomText: '사업장 사정으로 확정된 근무를 취소하게 되었습니다. 불편을 드려 죄송합니다.',
        hintText: '취소 사유를 입력하세요',
        cancelText: '닫기',
        confirmText: '확정 취소',
        selectWarning: '취소 사유를 선택해주세요',
        inputWarning: '취소 사유를 입력해주세요',
      );

  static Future<String?> _showReasonPicker(
    BuildContext context, {
    required String title,
    required String subtitle,
    required List<String> reasons,
    required String defaultCustomText,
    required String hintText,
    required String cancelText,
    required String confirmText,
    required String selectWarning,
    required String inputWarning,
  }) async {
    String? selectedReason;
    final customController = TextEditingController(text: defaultCustomText);
    
    final result = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            final isCustom = selectedReason == '기타';
            
            return StyledDialog(
              title: title,
              subtitle: subtitle,
              icon: Icons.cancel,
              headerColor: AppColors.error,
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // 라디오 리스트 (RadioGroup으로 groupValue/onChanged 위임)
                  RadioGroup<String>(
                    groupValue: selectedReason,
                    onChanged: (value) {
                      setDialogState(() => selectedReason = value);
                    },
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: reasons.map((reason) => RadioListTile<String>(
                        title: Text(
                          reason,
                          style: ResponsiveHelper.bodyStyle(context),
                        ),
                        value: reason,
                        // [DU629b · 판정207 §4] 사유 고르기 = 선택/활성 → brand. 손실 실행 색은 아래 단추(StyledDialogButton.danger · errorDark)가 맡는다.
                        activeColor: AppColors.brand,
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                      )).toList(),
                    ),
                  ),
                  
                  // 기타 선택 시 입력 필드
                  if (isCustom) ...[
                    SizedBox(height: ResponsiveHelper.spacing(context, 12)),
                    TextField(
                      controller: customController,
                      maxLines: 2,
                      maxLength: 100,
                      style: ResponsiveHelper.bodyStyle(context),
                      decoration: InputDecoration(
                        hintText: hintText,
                        hintStyle: ResponsiveHelper.bodyStyle(
                          context,
                          color: AppColors.grey400,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                        contentPadding: EdgeInsets.symmetric(
                          horizontal: ResponsiveHelper.spacing(context, 12),
                          vertical: ResponsiveHelper.spacing(context, 12),
                        ),
                        counterText: '',
                      ),
                      autofocus: false,
                    ),
                  ],
                ],
              ),
              actions: [
                StyledDialogButton.cancel(
                  text: cancelText,
                  onPressed: () { FocusManager.instance.primaryFocus?.unfocus(); Navigator.pop(dialogContext); },
                ),
                StyledDialogButton.danger(
                  text: confirmText,
                  onPressed: selectedReason == null
                      ? () {
                          ToastHelper.showWarning(selectWarning);
                        }
                      : () {
                          String finalReason;
                          if (isCustom) {
                            final customText = customController.text.trim();
                            if (customText.isEmpty) {
                              ToastHelper.showWarning(inputWarning);
                              return;
                            }
                            finalReason = customText;
                          } else {
                            finalReason = selectedReason!;
                          }
                          FocusManager.instance.primaryFocus?.unfocus();
                          Navigator.pop(dialogContext, finalReason);
                        },
                ),
              ],
            );
          },
        );
      },
    );
    customController.dispose();
    return result;
  }

  /// 서류 미등록 안내 다이얼로그 (서류 관리로 이동)
  /// 
  /// 사용 예:
  /// ```dart
  /// final shouldNavigate = await DialogHelper.showDocumentRequired(
  ///   context,
  ///   title: '서류 등록 필요',
  ///   missingDocuments: ['신분증', '통장사본'],
  /// );
  /// if (shouldNavigate) {
  ///   // 서류 관리 화면으로 이동
  /// }
  /// ```
  static Future<bool> showDocumentRequired(
    BuildContext context, {
    required String title,
    required List<String> missingDocuments,
  }) async {
    final theme = Theme.of(context);
    
    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => _buildDialog(
        dialogContext,
        title: title,
        icon: Icons.warning_amber_rounded,
        accentColor: AppColors.warning,
        body: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '지원하기 전에 서류 등록이 필요합니다.',
              style: ResponsiveHelper.bodyStyle(dialogContext),
            ),
            SizedBox(height: ResponsiveHelper.spacing(dialogContext, 16)),
            Container(
              padding: ResponsiveHelper.cardPadding(dialogContext),
              decoration: BoxDecoration(
                color: AppColors.warning.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(ResponsiveHelper.spacing(dialogContext, 8)),
                border: Border.all(color: AppColors.warning.withValues(alpha: 0.3)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.description_outlined,
                        size: ResponsiveHelper.iconSize(dialogContext, 20),
                        color: AppColors.warning,
                      ),
                      SizedBox(width: ResponsiveHelper.spacing(dialogContext, 8)),
                      // 같은 이유 — 배율이 커지면 머리글도 좁은 폭을 넘긴다.
                      Expanded(
                        child: Text(
                          '미등록 항목:',
                          style:
                              ResponsiveHelper.bodyStyle(dialogContext).copyWith(
                            fontWeight: FontWeight.bold,
                            color: AppColors.warning,
                          ),
                        ),
                      ),
                    ],
                  ),
                  SizedBox(height: ResponsiveHelper.spacing(dialogContext, 8)),
                  ...missingDocuments.map((doc) => Padding(
                        padding: EdgeInsets.only(
                          left: ResponsiveHelper.spacing(dialogContext, 8),
                          top: ResponsiveHelper.spacing(dialogContext, 4),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Padding(
                              padding: EdgeInsets.only(
                                  top: ResponsiveHelper.spacing(
                                      dialogContext, 6)),
                              child: Icon(
                                Icons.circle,
                                size:
                                    ResponsiveHelper.iconSize(dialogContext, 6),
                                color: AppColors.warning,
                              ),
                            ),
                            SizedBox(width: ResponsiveHelper.spacing(dialogContext, 8)),
                            // [R7-PREDEVICE-DISCLOSURE-RENDER.1A] 서류 이름이
                            //   자리를 양보한다. 맨 `Text` 였고, Row 는 자식에게
                            //   무한 폭을 주므로 긴 이름('통장 사본 (급여 계좌와
                            //   예금주가 같아야 합니다)')이 줄바꿈하지 못해
                            //   오른쪽으로 넘쳤다 — 실측 모든 폭·배율 조합에서
                            //   161~282px. 이름을 잘라내면 어떤 서류인지 알 수
                            //   없으므로 줄바꿈으로 푼다.
                            Expanded(
                              child: Text(
                                doc,
                                style: ResponsiveHelper.bodyStyle(
                                  dialogContext,
                                  color: AppColors.warning,
                                ),
                              ),
                            ),
                          ],
                        ),
                      )),
                ],
              ),
            ),
            SizedBox(height: ResponsiveHelper.spacing(dialogContext, 12)),
            Text(
              '설정 > 내 서류 관리에서\n서류를 등록해주세요.',
              style: ResponsiveHelper.smallStyle(
                dialogContext,
                color: theme.textTheme.bodySmall?.color,
              ),
            ),
          ],
        ),
        actions: [
          _cancelBtn(dialogContext, () => Navigator.pop(dialogContext, false), '취소'),
          _confirmBtn(
              dialogContext, () => Navigator.pop(dialogContext, true), '서류 등록하기', AppColors.warning),
        ],
      ),
    );
    return result ?? false;
  }

  // ═══════════════════════════════════════════════════════════
  // Private helpers
  // ═══════════════════════════════════════════════════════════

  /// 앱 통일 스타일 다이얼로그 프레임
  /// [리디자인] 그라데이션 헤더 제거 → White 기반, accentColor는 아이콘에만 사용
  static Widget _buildDialog(
    BuildContext context, {
    required String title,
    required Widget body,
    required List<Widget> actions,
    required IconData icon,
    required Color accentColor,
  }) {
    return Dialog(
      backgroundColor: AppColors.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      // [DU284 FL4] 큰 글자(배율>1.0)에서 좌우 바깥 여백 32 → 16(기준 §간격 '작은 320dp 16'). 키운 글자를 줄이지 않고
      //   폭을 준다 — 320·2.0 본문 폭 222 → 254 로 '계속하시겠습니까?'(237px) 같은 한 낱말이 한 줄에 든다. 기본 배율은 그대로.
      insetPadding: EdgeInsets.symmetric(
        horizontal: MediaQuery.textScalerOf(context).scale(1) > 1.0 ? 16 : 32,
        vertical: 24,
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 헤더 — White 기반, accentColor는 아이콘 컨테이너에만
            Padding(
              padding: EdgeInsets.fromLTRB(
                ResponsiveHelper.spacing(context, 20),
                ResponsiveHelper.spacing(context, 20),
                ResponsiveHelper.spacing(context, 20),
                0,
              ),
              // [DU1 구현49 F48-1] 큰 글자(배율>1.0)에서 제목이 아이콘 옆 좁은 폭에 갇혀 '변경사항 취/소' 로 음절에서
              //   끊겼다(320·2.0). 그때 제목이 아이콘 옆 한 줄에 안 들어가면 아이콘을 제목 **위**로 올려 전체 폭을 주고,
              //   그래도 넘치면 단어 단위로 묶는다. 기본 배율·들어가는 제목은 기존 가로 배치 그대로.
              child: LayoutBuilder(builder: (c, cons) {
                // [DU287 RF2] 머리 아이콘·10% 면 — 밝은 의미색은 읽히는 짝으로(아이콘 3:1, AppDialogColors)
                final accent = AppDialogColors.readableFill(accentColor);
                final iconBox = Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    icon,
                    color: accent,
                    size: ResponsiveHelper.iconSize(c, 22),
                  ),
                );
                final gap = ResponsiveHelper.spacing(c, 12);
                final style = _titleStyle(c);
                final enlarged = MediaQuery.textScalerOf(c).scale(1) > 1.0;
                final besideW = cons.maxWidth - 44 - gap;
                if (!enlarged || _fitsLine(c, title, style, besideW)) {
                  return Row(
                    children: [
                      iconBox,
                      SizedBox(width: gap),
                      // [DU285 FL3b] 기본 배율에서 아이콘 옆 한 줄에 안 들어가는 제목이 '그만둘 | 까요?'·'못했 | 어요' 로 음절에서
                      //   끊겼다 — 같은 자리에서 단어 단위로 묶는다. 들어가면 원문 그대로, 큰 글자 세로 전환 판정은 그대로다.
                      Expanded(child: _wordSafeText(c, title, style, besideW)),
                    ],
                  );
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    iconBox,
                    SizedBox(height: gap),
                    _wordSafeText(c, title, style, cons.maxWidth),
                  ],
                );
              }),
            ),
            // 본문
            //
            // [R7-PREDEVICE-DISCLOSURE-RENDER.1] 본문에 스크롤 주인이
            //   없었다. 이 셸은 `Column(mainAxisSize: min)` 이라 본문이
            //   길면 그만큼 그대로 넘쳤다 — 초대 수락 확인창의 근태·급여
            //   기준 고지가 실측에서 바닥으로 78~3,347px 넘쳤다(폭·배율
            //   조합별). 넘친 만큼은 읽을 수 없는 고지다.
            //
            //   `Flexible` + 스크롤로 **본문만** 접히게 한다. 헤더와 버튼
            //   행은 고정이므로 배율을 키워도 확인·취소 CTA 에 계속 닿는다.
            //   내용이 공간보다 짧으면 예전과 똑같이 그려진다(스크롤 뷰는
            //   내용 크기로 접힌다).
            Flexible(
              child: SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(
                  ResponsiveHelper.spacing(context, 20),
                  ResponsiveHelper.spacing(context, 16),
                  ResponsiveHelper.spacing(context, 20),
                  ResponsiveHelper.spacing(context, 4),
                ),
                child: body,
              ),
            ),
            // 버튼 행 — 구분선 제거, 여백만으로 콘텐츠와 분리
            Padding(
              padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 16)),
              // [DU1 구현49 F48-1] 큰 글자(배율>1.0)에서 가로 두 칸에 행동 글이 안 들어가 '계속 수/정' 으로 음절에서
              //   끊겼다(320·2.0). 역할을 아는 공용 행동(_confirmBtn/_cancelBtn)만일 때, 한 칸에 안 들어가는 글이 있으면
              //   **세로 전체 폭**으로 쌓고 주 행동을 위에 둔다(반환값·label 연결은 각 행동이 그대로 가진다).
              //   임의 actions(showCustom)·기본 배율·들어가는 글은 기존 가로 배치 그대로.
              child: LayoutBuilder(builder: (c, cons) {
                final gap = ResponsiveHelper.spacing(c, 8);
                final roles = actions.whereType<_DialogAction>().toList();
                final enlarged = MediaQuery.textScalerOf(c).scale(1) > 1.0;
                TextStyle styleOf(_DialogAction a) => a.primary ? _confirmStyle(c) : _cancelStyle(c);
                // 글 좌우 숨 쉴 틈(버튼 안쪽) — 이보다 좁으면 줄이 갈린다
                const inner = 16.0;
                Widget shown(_DialogAction a, double w) {
                  if (!enlarged || _fitsLine(c, a.label, styleOf(a), w - inner)) return a;
                  return a.builder(TextLayout.keepWords(a.label));
                }
                if (enlarged && roles.length == actions.length && actions.length >= 2) {
                  final per = (cons.maxWidth - gap * (actions.length - 1)) / actions.length;
                  if (roles.any((a) => !_fitsLine(c, a.label, styleOf(a), per - inner))) {
                    final ordered = [...roles.where((a) => a.primary), ...roles.where((a) => !a.primary)];
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (var i = 0; i < ordered.length; i++) ...[
                          if (i > 0) SizedBox(height: gap),
                          shown(ordered[i], cons.maxWidth),
                        ],
                      ],
                    );
                  }
                }
                final per = (cons.maxWidth - gap * (actions.length - 1)) / actions.length;
                return Row(
                  children: actions
                      .asMap()
                      .entries
                      .map((e) => Expanded(
                            child: Padding(
                              padding: EdgeInsets.only(left: e.key > 0 ? gap : 0),
                              child: e.value is _DialogAction ? shown(e.value as _DialogAction, per) : e.value,
                            ),
                          ))
                      .toList(),
                );
              }),
            ),
          ],
        ),
      ),
    );
  }

  /// 취소 버튼 — 흰 배경 + 얇은 테두리
  static Widget _cancelBtn(
    BuildContext context,
    VoidCallback onPressed,
    String text,
  ) {
    return _DialogAction(
      label: text,
      primary: false,
      builder: (shown) => DecoratedBox(
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: AppColors.border),
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            onTap: onPressed,
            borderRadius: BorderRadius.circular(10),
            // [DU1 구현49 F48-1] 실측 44.4(360·1.0) — 공통 기준 행동 최소 52(고정 높이 아님, 글이 커지면 늘어난다)
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 52),
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: ResponsiveHelper.spacing(context, 13)),
                child: Center(
                  child: _actionLabel(text, shown, _cancelStyle(context)),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 행동 글 — 단어 묶기로 표시 문자열이 바뀌면 접근성 이름은 원문으로 남긴다.
  static Widget _actionLabel(String raw, String shown, TextStyle style) {
    final t = Text(shown, style: style, textAlign: TextAlign.center);
    if (shown == raw) return t;
    return Semantics(label: raw, child: ExcludeSemantics(child: t));
  }

  /// 확인 버튼
  static Widget _confirmBtn(
    BuildContext context,
    VoidCallback onPressed,
    String text,
    Color color,
  ) {
    return _DialogAction(
      label: text,
      primary: true,
      // [DU287 RF2] 흰 글 채움 — 밝은 의미색은 읽히는 짝으로(error 3.68·warning 2.16 등 → 4.5 이상)
      builder: (shown) => Material(
        color: AppDialogColors.readableFill(color),
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(10),
          // [DU1 구현49 F48-1] 주 행동 최소 52(공통 기준)
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 52),
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: ResponsiveHelper.spacing(context, 13)),
              child: Center(
                child: _actionLabel(text, shown, _confirmStyle(context)),
              ),
            ),
          ),
        ),
      ),
    );
  }
}