// [12-07 U5 · 장부 R6-B2] 근로자의 행동 결과 '지원완료'는 공용 표 StatusPresentations.applied 한 곳에서 나온다.
//   예전 5곳이 info · infoDark · infoDeep 로 색이 갈렸다. 화면에서 문구·색을 직접 쓰지 않는다.
//   (R6-B1 '초대 확인'은 상태 이름이 아니라 행동 안내라 판정 J31 경계대로 보존 — 이 가드 대상 아님.)
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ALfit/presentation/presentation.dart';
import 'package:ALfit/theme/app_colors.dart';

void main() {
  test('U5-1 공용 표 값', () {
    expect(StatusPresentations.applied.label, '지원완료');
    expect(StatusPresentations.applied.fg, AppColors.infoDeep);
    expect(StatusPresentations.applied.bg, AppColors.infoBg);
  });

  test("U5-2 구조: lib 의 코드 줄에 '지원완료' 문자열 직접 사용 0(공용 표 제외)", () {
    final hits = <String>[];
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      final p = f.path.replaceAll('\\', '/');
      if (p == 'lib/presentation/status_tables.dart') continue;
      final lines = f.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final code = lines[i].split('//').first; // 주석 설명은 허용
        if (code.contains("'지원완료'")) hits.add('$p:${i + 1}');
      }
    }
    expect(hits, isEmpty);
  });
}
