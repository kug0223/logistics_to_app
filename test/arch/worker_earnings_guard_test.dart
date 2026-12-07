// [P3 · 2026-12-07] 근로자 월 수입 — 공용 회차 계산 한 곳 구조 시험.
//
//   판정 P3_earnings_definition_decision_1 §4: 홈 '수입 현황' · 수입 현황 화면 · 내 일정 'N월 요약' 은
//   WorkerEarnings.compute 결과만 소비한다. 화면마다 합계 식(지원서당 예상액 합산 · finalWage(실수령) 합산)을 다시 두면
//   2026-12-07 기기4 의 12,000 / 18,000 불일치·장기 중복·누락이 재발한다.
//
//   규칙(주석 제외 원문):
//     WE-1 세 화면은 WorkerEarnings.compute( 를 부른다.
//     WE-2 lib 어디에도 옛 합계 함수 이름(getConfirmedIncome · getTotalIncome · isScheduledIncome · settlementPendingCount ·
//          getConfirmedShiftCount)이 없다(되살리기 금지).
//     WE-3 세 화면(같은 화면의 part 포함)은 finalWage 를 읽지 않고, 금액을 += 로 쌓지 않는다.
//          expectedShiftWage( 는 수입 현황의 '검토중' 지원 줄 한 곳만(수입 합계 밖).
//     WE-4 공용 계산의 장기 날짜 펼치기는 LongTermDay(서버 longTermEligibleOnDay 와 같은 규칙)를 쓴다.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _screens = <String, List<String>>{
  'home': [
    'lib/screens/user/user_home_screen.dart',
    'lib/screens/user/user_home_header.dart',
    'lib/screens/user/user_home_hero.dart',
    'lib/screens/user/user_home_cards.dart',
    'lib/screens/user/user_home_recommend.dart',
    'lib/screens/user/user_home_layout.dart',
  ],
  'income': ['lib/screens/user/income_detail_screen.dart'],
  'schedule': [
    'lib/screens/user/my_schedule_screen.dart',
    'lib/screens/user/my_schedule_screen_sections.dart',
  ],
};

const _shared = 'lib/utils/worker_earnings.dart';
final _oldNames = RegExp(r'\b(getConfirmedIncome|getTotalIncome|getTotalIncomeDetail|isScheduledIncome|'
    r'settlementPendingCount|getConfirmedShiftCount)\b');
final _accumulate = RegExp(r'\+=\s*[^;]*\b(w|wage|amount|income|finalWage|perShift)\b', caseSensitive: false);

String code(String path) {
  final f = File(path);
  if (!f.existsSync()) return '';
  return f
      .readAsStringSync()
      .split('\n')
      .map((l) {
        final i = l.indexOf('//');
        return i < 0 ? l : l.substring(0, i);
      })
      .join('\n');
}

/// 위반 목록 — 음성 대조(옛 화면 원문) 때도 같은 함수를 쓴다.
List<String> violations() {
  final out = <String>[];
  _screens.forEach((name, files) {
    final src = files.map(code).join('\n');
    if (!src.contains('WorkerEarnings.compute(')) out.add('WE-1 $name: WorkerEarnings.compute( 없음');
    if (RegExp(r'\bfinalWage\b').hasMatch(src)) out.add('WE-3 $name: finalWage 직접 읽기');
    for (final m in _accumulate.allMatches(src)) {
      out.add('WE-3 $name: 금액 누적 "${m.group(0)}"');
    }
    final shift = 'expectedShiftWage('.allMatches(src).length;
    if (shift > (name == 'income' ? 1 : 0)) out.add('WE-3 $name: expectedShiftWage( $shift 회');
  });
  for (final e in Directory('lib').listSync(recursive: true)) {
    if (e is! File || !e.path.endsWith('.dart')) continue;
    final p = e.path.replaceAll('\\', '/');
    if (p == _shared) continue;
    final m = _oldNames.firstMatch(code(p));
    if (m != null) out.add('WE-2 $p: ${m.group(0)}');
  }
  final shared = code(_shared);
  if (!shared.contains('LongTermDay.workDaysInMonth(') || shared.contains('isWorkingOnDate(')) {
    out.add('WE-4 $_shared: LongTermDay 아님');
  }
  return out;
}

void main() {
  test('WE 근로자 월 수입은 공용 회차 계산 한 곳', () {
    expect(violations(), isEmpty);
  });

  test('WE-0 검출기 양성 — 옛 꼴을 잡는다', () {
    expect(_accumulate.hasMatch('        wageScheduled += w;'), isTrue);
    expect(_accumulate.hasMatch('        total += perShift * shifts;'), isTrue);
    expect(_oldNames.hasMatch('CalendarHelper.getConfirmedIncome(_attendances, now)'), isTrue);
    expect(_accumulate.hasMatch('    n += app.isLongTermApplication ? 1 : 0;'), isFalse);
  });
}
