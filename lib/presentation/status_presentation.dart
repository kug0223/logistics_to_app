// [A7 표시 공통 · 2026-12-03] 상태 하나를 화면에 내는 **한 벌**(문구 · 짧은 문구 · 색 짝 · 아이콘).
//
//   같은 상태를 화면마다 다른 말·다른 색으로 내던 것을 한 곳에서 정한다(전수 목록 A7_inventory.md).
//   색은 의미(톤)로 고르고 톤 → AppColors 짝은 여기 한 곳에서만 정한다(디자인 기준 C3 · PP-STATUS-PAIR):
//     success 확정·완료 · warning 내가 할 일이 있는 대기 · error 노쇼·결근 같은 명시적 문제 ·
//     check 확인 필요(purple) · brand 일반 정보·진행 · info 안내 의미에만(계약 서명 대기·모집 중은 대표 12-04 J36 으로 brand 이행 완료) ·
//     scheduled 정상 예약 · neutral 끝났거나 할 일 없음(거절·취소·만료).
//   위험색(error)은 '지금 문제'에만 — 거절·취소·무효 같은 지난 사건은 neutral.
//   모르는 값은 추측하지 않고 '확인 필요'(check)로 낸다.
import 'package:flutter/material.dart';

import '../theme/app_colors.dart';
import '../widgets/common/styled_container.dart' show StatusBadge;

/// 상태 색의 의미.
enum StatusTone { success, warning, error, check, brand, info, scheduled, neutral }

/// 같은 의미 = 같은 색 짝. 작은 칩·배지는 [fg] 글자 + [bg] 바탕, 점·막대·아이콘 하나는 [solid].
@immutable
class StatusColors {
  const StatusColors({required this.fg, required this.bg, required this.solid});
  final Color fg;
  final Color bg;
  final Color solid;
}

extension StatusToneColors on StatusTone {
  StatusColors get colors {
    switch (this) {
      case StatusTone.success:
        return const StatusColors(fg: AppColors.successDark, bg: AppColors.successBg, solid: AppColors.success);
      case StatusTone.warning:
        return const StatusColors(fg: AppColors.warningDark, bg: AppColors.warningBg, solid: AppColors.warning);
      case StatusTone.error:
        return const StatusColors(fg: AppColors.errorDark, bg: AppColors.errorBg, solid: AppColors.error);
      case StatusTone.check:
        return const StatusColors(fg: AppColors.purpleDark, bg: AppColors.purpleBg, solid: AppColors.purple);
      case StatusTone.brand:
        return const StatusColors(fg: AppColors.brand, bg: AppColors.brandSurface, solid: AppColors.brand);
      case StatusTone.info:
        return const StatusColors(fg: AppColors.infoDeep, bg: AppColors.infoBg, solid: AppColors.info);
      case StatusTone.scheduled:
        return const StatusColors(fg: AppColors.scheduledDark, bg: AppColors.scheduledBg, solid: AppColors.scheduled);
      case StatusTone.neutral:
        return const StatusColors(fg: AppColors.textSecondary, bg: AppColors.grey100, solid: AppColors.grey500);
    }
  }
}

/// 누가 보는 화면인가 — 같은 상태라도 할 일이 다르면 말이 다르다(예: 계약 서명 대기 → 근로자에겐 '서명 필요').
enum StatusAudience { admin, worker }

/// 상태 하나의 표시.
@immutable
class StatusPresentation {
  const StatusPresentation(
    this.label,
    this.tone, {
    String? short,
    this.icon,
    this.outlined = false,
    this.known = true,
  }) : _short = short;

  /// 문장·제목에 쓰는 문구.
  final String label;
  final String? _short;

  /// 칩·배지에 쓰는 짧은 문구(따로 없으면 [label]).
  String get short => _short ?? label;
  final StatusTone tone;
  final IconData? icon;

  /// 바탕 없이 테두리로 그리는 상태(미공개처럼 '아직 시작 전' — 취소와 같은 회색 면으로 보이지 않게).
  final bool outlined;

  /// 표에 있는 값인가(false = 알 수 없는 값 → '확인 필요').
  final bool known;

  StatusColors get colors => tone.colors;
  Color get fg => tone.colors.fg;
  Color get bg => outlined ? Colors.transparent : tone.colors.bg;
  Color get solid => tone.colors.solid;

  /// 앱 공통 배지(StatusBadge)로 그린다.
  Widget badge({bool shortLabel = true, bool withIcon = true}) => StatusBadge(
        label: shortLabel ? short : label,
        backgroundColor: bg,
        textColor: fg,
        icon: withIcon ? icon : null,
      );

  /// 알 수 없는 상태 값.
  static const unknown = StatusPresentation('확인 필요', StatusTone.check, icon: Icons.help_outline, known: false);

  @override
  bool operator ==(Object other) =>
      other is StatusPresentation &&
      other.label == label &&
      other.short == short &&
      other.tone == tone &&
      other.icon == icon &&
      other.outlined == outlined &&
      other.known == known;

  @override
  int get hashCode => Object.hash(label, short, tone, icon, outlined, known);

  @override
  String toString() => 'StatusPresentation($label/$short · ${tone.name}${known ? '' : ' · unknown'})';
}
