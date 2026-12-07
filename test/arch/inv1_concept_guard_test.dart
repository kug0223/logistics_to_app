// [INV1 · 2026-12-07] 개념 전체 목록(CONCEPT_INVENTORY_full_1) 빈칸 G10·G11·G12 의 사본 재발 방지 구조 가드.
//
//   G10  슬롯 마감 시각(시작 − N 시간) — `.subtract(Duration(hours: …))` 는 lib/time/slot_deadline.dart
//        (SlotDeadline.hoursBeforeStart) 밖에서 0. 허용: 마감 설정 화면의 예시 문구 1줄(시각 계산이 아니라 '09:00 시작 → HH:MM' 예시).
//   G11  임금 형태·지급 주기 라벨 — 리터럴 '시급'·'일급'·'월급'·'주급'·'시급제'·'일급제' 는 정본
//        (lib/presentation/money_format.dart Money.wageTypeLabelOrNull · pay_schedule_group_text.dart
//        PayScheduleGroupText.scheduleTypeLabelOrNull) 밖에서 허용 목록뿐. 허용 목록은 매핑·폴백이 정본과 달라
//        판정 대기(INV1 보고서 §판정 필요)이거나 선택 UI·키워드 목록이다 — 판정 뒤 지우며 줄인다.
//   G12a 주차 — '월요일 산술 + 주차 번호'(weekday 로 날짜 이동 · `~/ 7) + 1`)는 Kst.weekStart(lib/time/kst.dart)와
//        PayslipPeriodHelper.weeksOfMonth/weekOfWorkDate(lib/screens/payroll/payslip_period_helper.dart) 밖에서 0.
//   G12b 요일 표기 배열 — `['월', '화', …]`·`['', '월', …]`·`['일', '월', …]` 는 Kst.weekdaysKo 밖에서 허용 목록뿐.
//        KST 날짜 표기는 Kst.weekdayKo(근무일) 를 쓴다. 허용: 요일 선택·달력 머리 UI · workDays 문자열 판정 로직 ·
//        지급 요일 번호(payScheduleDay) 라벨.
//   규칙(hhmm_parse_guard 와 같은 방식): 주석 줄(`//` 로 시작)은 세지 않고, 줄 끝 `// …` 주석은 떼고 본다.
//   허용은 경로 → 줄 내용(앞뒤 공백 제거) → 개수로 정확히 고정한다(같은 파일 다른 줄 · 초과 개수 = 위반).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

typedef Allow = Map<String, Map<String, int>>;

final _tailComment = RegExp(r'\s//\s.*$');

/// 한 파일의 위반 줄 — `경로:줄번호: 내용`.
List<String> scanWith(RegExp re, Set<String> homes, Allow allowed, String path, String src) {
  if (homes.contains(path)) return const [];
  final allow = Map<String, int>.of(allowed[path] ?? const {});
  final bad = <String>[];
  final lines = src.split('\n');
  for (var i = 0; i < lines.length; i++) {
    final t = lines[i].trim();
    if (t.startsWith('//')) continue;
    if (!re.hasMatch(t.replaceFirst(_tailComment, ''))) continue;
    final left = allow[t] ?? 0;
    if (left > 0) {
      allow[t] = left - 1;
      continue;
    }
    bad.add('$path:${i + 1}: $t');
  }
  return bad;
}

List<String> scanLibWith(RegExp re, Set<String> homes, Allow allowed) {
  final bad = <String>[];
  for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
    final p = f.path.replaceAll('\\', '/');
    if (!p.endsWith('.dart')) continue;
    bad.addAll(scanWith(re, homes, allowed, p, f.readAsStringSync()));
  }
  return bad..sort();
}

void expectAllowListFresh(Allow allowed) {
  for (final e in allowed.entries) {
    final src = File(e.key).readAsStringSync();
    for (final l in e.value.entries) {
      final n = src.split('\n').where((x) => x.trim() == l.key).length;
      expect(n, l.value, reason: '${e.key}: ${l.key}');
    }
  }
}

// ── G10 ─────────────────────────────────────────────────────────────
final g10Re = RegExp(r'\.subtract\(\s*Duration\(\s*hours\s*:');
const g10Homes = {'lib/time/slot_deadline.dart'};
const Allow g10Allowed = {
  // 마감 설정 화면 예시 문구('예: 09:00 시작 → 07:00 마감') — 근무일·KST 시각 계산이 아니다.
  'lib/screens/business_admin/to_management/widgets/to_deadline_section.dart': {
    'final example = DateTime.utc(2024, 1, 1, 9, 0).subtract(Duration(hours: hoursBefore));': 1,
  },
};

// ── G11 ─────────────────────────────────────────────────────────────
final g11Re = RegExp(r'''(['"])(시급|일급|월급|주급|시급제|일급제)\1''');
const g11Homes = {
  'lib/presentation/money_format.dart',
  'lib/presentation/pay_schedule_group_text.dart',
};
const Allow g11Allowed = {
  // 판정 필요 — 모르는 값의 폴백이 '시급'(두 클래스 · ContractSlot·ContractSnapshot).
  'lib/models/core/employment_contract_model.dart': {
    "case 'hourly':  return '시급';": 2,
    "case 'daily':   return '일급';": 2,
    "case 'monthly': return '월급';": 2,
    "default:        return '시급';": 2,
  },
  // 판정 필요 — 'monthly' 를 '급여'로 표기(정본은 '월급').
  'lib/models/core/wage_detail_model.dart': {"return '시급';": 1, "return '일급';": 1},
  'lib/screens/business_admin/to_management/widgets/to_work_detail_card.dart': {
    "case 'hourly': return '시급';": 1,
    "case 'daily':  return '일급';": 1,
  },
  // 판정 필요 — hourly 가 아니면 모두 '일급'.
  'lib/screens/business_admin/admin_contract_management_screen.dart': {
    "' / \${contract.snapshot.wageType == 'hourly' ? '시급' : '일급'}',": 1,
  },
  'lib/screens/payroll/payslip_pdf_builder.dart': {
    "addRow('임금 형태', d.wageDetail.wageType == 'hourly' ? '시급제' : '일급제');": 1,
    "final wageLabel = wd.wageType == 'hourly' ? '시급' : '일급';": 1,
  },
  // 판정 필요 — 지급 주기 same_day/next_day 를 '일급'으로(임금 형태와 다른 개념).
  'lib/utils/payroll_excel_helper.dart': {
    "'monthly'                  => '월급',": 1,
    "'weekly'                   => '주급',": 1,
    "'same_day' || 'next_day'   => '일급',": 1,
  },
  // 판정 필요 — '…제' 표기 · 모르는 값 '다른 급여 기준'.
  'lib/widgets/dialogs/alternative_work_offer_sheet.dart': {
    "? '일급제'": 1,
    ": (wageType == 'hourly' ? '시급제' : '다른 급여 기준');": 1,
  },
  // 판정 필요 — hourly·daily 가 아니면 '월급'.
  'lib/widgets/dialogs/apply/apply_confirm_dialog.dart': {
    "final typeStr = work.wageType == 'hourly' ? '시급' : work.wageType == 'daily' ? '일급' : '월급';": 1,
  },
  'lib/widgets/dialogs/apply/longterm_apply_sheet.dart': {
    "'\${work.wageType == 'hourly' ? '시급' : work.wageType == 'daily' ? '일급' : '월급'} \${Money.won(work.wage)}';": 1,
  },
  // 급여 내역 행 이름(일급 근무의 기본 행 · '일급 (전체)') — 매핑 아님.
  'lib/widgets/dialogs/wage/wage_detail_dialog_sections.dart': {
    "? (absenceDeduction > 0 ? '일급 (전체)' : '일급')": 1,
  },
  // 선택 UI 라벨(임금 형태·지급 주기 고르기) — 매핑 아님.
  'lib/widgets/pickers/create_edit_work_detail_dialog.dart': {"label: '시급',": 1, "label: '일급',": 1},
  'lib/widgets/pickers/create_edit_work_detail_pay_sections.dart': {
    "('weekly',   '주급', Icons.date_range),": 1,
    "('monthly',  '월급', Icons.calendar_month),": 1,
  },
  // 계약 조항 키워드 목록(조항 분류) — 라벨 아님.
  'lib/utils/contract_article_parser.dart': {"'임금', '시급', '일급', '월급', '급여', '지급일',": 1},
  // 예상 일급을 못 만들 때의 카드 폴백 — 매핑 아님(판정 후보로 보고).
  'lib/widgets/user/cards/user_to_card.dart': {
    "if (_expectedDaily != null) return ExpectedWageText.rateRange(r) ?? '시급';": 1,
  },
};

// ── G12a ────────────────────────────────────────────────────────────
final g12aRe = RegExp(r'Duration\(\s*(days|hours)\s*:[^)]*weekday'
    r'|~/\s*7\)\s*\+\s*1'
    r'|\(\s*\d+\s*-\s*[\w.!]+\.weekday'
    r'|weekday\s*-\s*DateTime\.monday'
    r'|\.day\s*-\s*\(?\s*[\w.!]+\.weekday'
    r'|days:\s*\(?\s*[\w.!]+\.weekday');
const g12aHomes = {'lib/time/kst.dart', 'lib/screens/payroll/payslip_period_helper.dart'};
const Allow g12aAllowed = {};

// ── G12b ────────────────────────────────────────────────────────────
final g12bRe = RegExp(r"""\[\s*(''\s*,\s*)?'(월|일)'\s*,\s*'(화|월)'\s*,""");
const g12bHomes = {'lib/time/kst.dart'};
const Allow g12bAllowed = {
  // workDays 문자열 순서·휴무 판정 로직(표기 아님).
  'lib/models/core/application_model.dart': {"final weekDays = ['월', '화', '수', '목', '금', '토', '일'];": 1},
  'lib/models/core/to_model.dart': {"final all = ['월', '화', '수', '목', '금', '토', '일'];": 2},
  'lib/screens/user/home_recruitable_projection.dart': {
    "static const _dowLabels = ['월', '화', '수', '목', '금', '토', '일'];": 1,
  },
  'lib/screens/user/user_home_recommend.dart': {"const dowLabels = ['월', '화', '수', '목', '금', '토', '일'];": 1},
  'lib/utils/format_helper.dart': {"const weekdays = ['월', '화', '수', '목', '금'];": 1},
  // 지급 요일 번호(payScheduleDay 1–7) 라벨 — 날짜가 아니다.
  'lib/models/core/employment_contract_model.dart': {
    "static const _weekdayLabels = ['', '월', '화', '수', '목', '금', '토', '일'];": 1,
  },
  'lib/models/core/work_detail_data.dart': {
    "static const _weekdayLabels = ['', '월', '화', '수', '목', '금', '토', '일'];": 1,
  },
  'lib/screens/business_admin/to_management/widgets/to_work_detail_card.dart': {
    "static const _weekdayLabels = ['', '월', '화', '수', '목', '금', '토', '일'];": 1,
  },
  'lib/widgets/pickers/create_edit_work_detail_editor.dart': {
    "'\${const ['월', '화', '수', '목', '금', '토', '일'][(day - 1).clamp(0, 6)]}요일';": 1,
  },
  // 요일 선택·달력 머리 UI(의도된 순서 · 일요일 시작 포함).
  'lib/widgets/pickers/create_edit_work_detail_pay_sections.dart': {
    "static const _weekdays = ['월', '화', '수', '목', '금', '토', '일'];": 1,
  },
  'lib/screens/business_admin/to_management/widgets/to_date_selector.dart': {
    "const weekdays = ['일', '월', '화', '수', '목', '금', '토'];": 1,
    "const weekdays = ['월', '화', '수', '목', '금', '토', '일'];": 1,
  },
  'lib/screens/common/onboarding_screen.dart': {"['일', '월', '화', '수', '목', '금', '토'].map((d) {": 1},
  'lib/widgets/calendar/carrot_style_calendar.dart': {"const weekdays = ['일', '월', '화', '수', '목', '금', '토'];": 1},
};

void main() {
  group('[INV1-ARCH] 개념 사본 금지 G10·G11·G12', () {
    test('INV1-0a 검출기 양성 — 옛 꼴', () {
      const p = 'lib/screens/x.dart';
      expect(scanWith(g10Re, g10Homes, g10Allowed, p,
              'final d = Kst.atMinutes(day, m).subtract(Duration(hours: n));\n.subtract( Duration( hours: 2));'),
          hasLength(2));
      expect(scanWith(g11Re, g11Homes, g11Allowed, p, '''
switch (t) { case 'hourly': return '시급'; case 'daily': return "일급"; }
'weekly' => '주급',
final s = isH ? '시급제' : '일급제';
'''), hasLength(3));
      expect(scanWith(g12aRe, g12aHomes, g12aAllowed, p, '''
final mon = d.subtract(Duration(days: d.weekday - 1));
final no = ((d.day - 1) ~/ 7) + 1;
final k = (1 - first.weekday + 7) % 7;
final m2 = DateTime.utc(d.year, d.month, d.day - (d.weekday - 1));
final m3 = d.weekday - DateTime.monday;
'''), hasLength(5));
      expect(scanWith(g12bRe, g12bHomes, g12bAllowed, p, '''
const wd = ['월', '화', '수', '목', '금', '토', '일'];
const w2 = ['', '월', '화', '수', '목', '금', '토', '일'];
const w3 = ['일', '월', '화', '수', '목', '금', '토'];
'''), hasLength(3));
    });

    test('INV1-0b 검출기 음성 — 주석 · 줄 끝 주석 · 다른 문구 · 집', () {
      const p = 'lib/screens/x.dart';
      const src = '''
// final d = start.subtract(Duration(hours: n));
final List<String> workDays; // ['월', '화', ...]
final a = '시급 11,000원';
final b = '주급 정산';
final c = d.weekday == DateTime.sunday;
final e = now.subtract(Duration(minutes: 5));
final f = Kst.weekdayKo(d);
''';
      expect(scanWith(g10Re, g10Homes, g10Allowed, p, src), isEmpty);
      expect(scanWith(g11Re, g11Homes, g11Allowed, p, src), isEmpty);
      expect(scanWith(g12aRe, g12aHomes, g12aAllowed, p, src), isEmpty);
      expect(scanWith(g12bRe, g12bHomes, g12bAllowed, p, src), isEmpty);
      expect(scanWith(g10Re, g10Homes, g10Allowed, 'lib/time/slot_deadline.dart', '.subtract(Duration(hours: n));'),
          isEmpty);
      expect(scanWith(g11Re, g11Homes, g11Allowed, 'lib/presentation/money_format.dart', "'hourly' => '시급',"),
          isEmpty);
    });

    test('INV1-0c 허용은 줄 내용·개수까지', () {
      const p = 'lib/models/core/to_model.dart';
      const ok = "final all = ['월', '화', '수', '목', '금', '토', '일'];";
      expect(scanWith(g12bRe, g12bHomes, g12bAllowed, p, '$ok\n$ok\n'), isEmpty);
      expect(scanWith(g12bRe, g12bHomes, g12bAllowed, p, '$ok\n$ok\n$ok\n'), hasLength(1));
      expect(scanWith(g12bRe, g12bHomes, g12bAllowed, p, "const wd = ['월', '화', '수', '목', '금', '토', '일'];"),
          hasLength(1));
    });

    test('INV1-G10 마감 시각 사본 0 — SlotDeadline.hoursBeforeStart 하나', () {
      final bad = scanLibWith(g10Re, g10Homes, g10Allowed);
      expect(bad, isEmpty, reason: '슬롯 마감은 SlotDeadline.hoursBeforeStart(lib/time/slot_deadline.dart):\n${bad.join('\n')}');
    });

    test('INV1-G11 임금 형태·지급 주기 라벨 리터럴 = 허용 목록뿐', () {
      final bad = scanLibWith(g11Re, g11Homes, g11Allowed);
      expect(bad, isEmpty,
          reason: '라벨은 Money.wageTypeLabelOrNull · PayScheduleGroupText.scheduleTypeLabelOrNull:\n${bad.join('\n')}');
    });

    test('INV1-G12a 월요일 산술·주차 번호 = Kst.weekStart · PayslipPeriodHelper 밖 0', () {
      final bad = scanLibWith(g12aRe, g12aHomes, g12aAllowed);
      expect(bad, isEmpty, reason: '주차는 PayslipPeriodHelper.weeksOfMonth/weekOfWorkDate:\n${bad.join('\n')}');
    });

    test('INV1-G12b 요일 표기 배열 = 허용 목록뿐', () {
      final bad = scanLibWith(g12bRe, g12bHomes, g12bAllowed);
      expect(bad, isEmpty, reason: 'KST 날짜 요일은 Kst.weekdayKo:\n${bad.join('\n')}');
    });

    test('INV1-ALLOW 허용 줄이 실제로 남아 있다(목록이 낡지 않게)', () {
      expectAllowListFresh(g10Allowed);
      expectAllowListFresh(g11Allowed);
      expectAllowListFresh(g12bAllowed);
    });
  });
}
