// [R3-T2 · 2026-12-04] 공용 위젯 A 정리의 '화면 출력 그대로' 증명.
//   ① 하드 색 → AppColors 토큰: 바꾼 토큰이 예전 리터럴과 같은 값인가(값이 다르면 J38 표식으로 남겼다).
//   ② schedule_card 지원 상태(6 값): 예전 switch 의 문구·색·바탕·아이콘 == StatusPresentations(근로자 · 짧은 이름) + 톤 색.
//      표가 바뀌면 이 카드도 바뀐다 — 바꾸려면 판정(J31·J32) 뒤 이 시험을 같이 고친다.
import 'package:ALfit/models/core/application_model.dart' show AppStatus;
import 'package:ALfit/presentation/presentation.dart';
import 'package:ALfit/theme/app_colors.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('하드 색 → 같은 값 토큰', () {
    expect(AppColors.surface, Colors.white);
    expect(AppColors.textOnDark, Colors.white);
    expect(AppColors.grey100, const Color(0xFFF5F5F5));
    expect(AppColors.grey200, const Color(0xFFEEEEEE));
    expect(AppColors.grey300, const Color(0xFFE0E0E0));
    expect(AppColors.warningDarkest, const Color(0xFFE65100));
    expect(AppColors.surface.withValues(alpha: 0.4), Colors.white.withValues(alpha: 0.4));
  });

  test('schedule_card 지원 상태 6 값 = 예전 switch', () {
    // 예전 _getStatusInfo(String) 의 값(문구 · 글자색 · 바탕 · 아이콘).
    final old = <String, (String, Color, Color, IconData)>{
      AppStatus.confirmed: ('확정', AppColors.successDark, AppColors.successBg, Icons.check_circle),
      AppStatus.pending: ('대기', AppColors.warningDark, AppColors.warningBg, Icons.schedule),
      AppStatus.contractPending: ('계약 진행 중', AppColors.brand, AppColors.brandSurface, Icons.assignment_outlined),
      // [R6-T1b J34 · 의도된 기대 변경] 근로자 거절 = '지원 종료'(관리자 표 '거절' 유지) · 색·아이콘 같음.
      AppStatus.rejected: ('지원 종료', AppColors.textSecondary, AppColors.grey100, Icons.cancel),
      AppStatus.canceled: ('취소', AppColors.textSecondary, AppColors.grey100, Icons.remove_circle_outline),
      AppStatus.autoCanceled: ('자동 취소', AppColors.textSecondary, AppColors.grey100, Icons.block),
    };
    for (final e in old.entries) {
      final p = StatusPresentations.ofApplication(e.key, audience: StatusAudience.worker);
      final c = p.tone.colors;
      expect((p.short, c.fg, c.bg, p.icon), e.value, reason: e.key);
    }
  });
}
