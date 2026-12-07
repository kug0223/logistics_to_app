// [U1 · 판정 A-1 · 2026-12-07] 모집 마감 표시 판정의 화면 사본 금지.
//
//   공고 머리 · 날짜 칩 · 업무 행 · 업무 배지 · 목록 분류 · 명단 머리 · 업무 관리 창은 마감 여부를
//   lib/utils/close_state_utils.dart(CloseStateUtils — 업무 행 판정 1개 · 머리 = 행들의 합성)에서 받는다.
//   화면이 `slot.isEffectivelyClosed || work.isEffectivelyClosed(…) || …` 같은 조합식을 다시 쓰면 머리와 행이
//   다시 갈라진다(P11 G9R: 머리 모집중 · 행 마감).
//
//   규칙(연결 파일 · 주석 줄 제외 · 줄 단위):
//     CS-1 `isEffectivelyClosed` 0.
//     CS-2 슬롯 저장 상태 직접 읽기(`slot.isClosed` · `sl.isClosed` · `SlotStatus.closed`) 0 —
//          허용: persistedOpenShortage(저장 상태 기준 부족 · 초대 수명 계약 · 판정 A-1 보존 경계) 1줄.
//     CS-3 업무 `.isTimeExpired` 0 — 허용: 업무 관리 창의 '시간만료' 이름 분기 1줄(마감 여부가 아니라 이름 선택).
//     CS-4 마감을 말하는 연결 파일은 `CloseStateUtils.` 를 부른다.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 연결 파일 → CloseStateUtils 호출 필수 여부.
const Map<String, bool> connectionFiles = {
  'lib/widgets/admin/cards/admin_work_detail.dart': true,
  'lib/widgets/admin/cards/admin_to_group_card.dart': true,
  'lib/widgets/admin/cards/admin_to_group_card_lines.dart': false,
  'lib/models/ui/admin_to_list_ui_models.dart': true,
  'lib/screens/business_admin/workforce_management/workforce_list_view.dart': false,
  'lib/screens/business_admin/dialogs/work_applicants_dialog_header.dart': true,
  'lib/screens/business_admin/dialogs/work_detail_management_dialog.dart': true,
};

/// 경로 → 허용 줄(앞뒤 공백 제거) → 개수.
const Map<String, Map<String, int>> _allowed = {
  'lib/models/ui/admin_to_list_ui_models.dart': {
    'if (sl != null && (sl.isManualClosed || sl.isClosed)) return 0;': 1,
  },
  'lib/screens/business_admin/dialogs/work_detail_management_dialog.dart': {
    'if (work.isTimeExpired) return _WDS.timeExpired;': 1,
  },
};

final _rules = <String, RegExp>{
  'CS-1': RegExp(r'\bisEffectivelyClosed\b'),
  'CS-2': RegExp(r'\b(slot|sl)\??\.isClosed\b|\bSlotStatus\.closed\b'),
  'CS-3': RegExp(r'\.isTimeExpired\b'),
};

/// 한 파일의 위반 — `규칙 경로:줄: 내용`.
List<String> scanCloseCopies(String path, String src, {bool requireUtils = false}) {
  final allow = Map<String, int>.of(_allowed[path] ?? const {});
  final bad = <String>[];
  final lines = src.replaceAll('\r\n', '\n').split('\n');
  var callsUtils = false;
  for (var i = 0; i < lines.length; i++) {
    final t = lines[i].trim();
    if (t.startsWith('//')) continue;
    final code = t.contains(' //') ? t.substring(0, t.indexOf(' //')) : t;
    if (code.contains('CloseStateUtils.')) callsUtils = true;
    for (final r in _rules.entries) {
      if (!r.value.hasMatch(code)) continue;
      final left = allow[t] ?? 0;
      if (left > 0) {
        allow[t] = left - 1;
        continue;
      }
      bad.add('${r.key} $path:${i + 1}: $t');
    }
  }
  if (requireUtils && !callsUtils) bad.add('CS-4 $path: CloseStateUtils 호출 없음');
  return bad;
}

List<String> scanConnections() {
  final bad = <String>[];
  connectionFiles.forEach((p, req) {
    final f = File(p);
    if (!f.existsSync()) {
      bad.add('missing $p');
      return;
    }
    bad.addAll(scanCloseCopies(p, f.readAsStringSync(), requireUtils: req));
  });
  return bad..sort();
}

void main() {
  group('[U1-ARCH] 마감 판정 화면 사본 금지', () {
    test('CS-0a 검출기 양성 — 옛 업무 행 조합식(HEAD admin_work_detail 꼴)', () {
      const src = '''
    final isClosed = (widget.toItem.slot?.isEffectivelyClosed ?? false) ||
        (slotDate != null
            ? widget.work.isEffectivelyClosed(slotDate)
            : widget.work.isClosed || widget.work.isTimeExpired) ||
        isFull;
    if (slot != null && slot.isClosed) return true;
    if (s.status == SlotStatus.closed) return true;
''';
      final bad = scanCloseCopies('lib/widgets/admin/cards/admin_work_detail.dart', src, requireUtils: true);
      expect(bad.where((b) => b.startsWith('CS-1')).length, 2);
      expect(bad.where((b) => b.startsWith('CS-2')).length, 2);
      expect(bad.where((b) => b.startsWith('CS-3')).length, 1);
      expect(bad.where((b) => b.startsWith('CS-4')).length, 1);
    });

    test('CS-0b 검출기 음성 — 주석 · 공통 판정 호출 · 허용 줄', () {
      const src = '''
// final isClosed = slot.isEffectivelyClosed || work.isTimeExpired;
    final isClosed = CloseStateUtils.isWorkRowClosed(item, to, work, now); // slot.isClosed 는 공통 판정이 본다
    if (sl != null && (sl.isManualClosed || sl.isClosed)) return 0;
''';
      expect(scanCloseCopies('lib/models/ui/admin_to_list_ui_models.dart', src, requireUtils: true), isEmpty);
    });

    test('CS-1~4 연결 파일 — 화면 사본 0', () {
      expect(scanConnections(), isEmpty);
    });
  });
}
