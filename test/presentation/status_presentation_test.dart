// [A7 표시 공통 · 2026-12-03] 상태 표시 표 단위 시험.
//
//   P1 모든 상태 값이 표에 있다 — enum 은 .values 전수, 문자열 상수(AppStatus · AttendanceModel · TOStatus)는
//      모델 원문에서 상수를 읽어 전수(새 상수가 생기면 표에 넣기 전까지 실패).
//   P2 알 수 없는 값 · null · 빈 값 → '확인 필요'(근태는 '근태 확인 필요') — 결근·취소 같은 다른 상태로 접지 않는다.
//   P3 보는 사람별 차이는 정해 둔 값만(나머지는 관리자 표와 같다).
//   P4 톤 → 색 짝은 AppColors 의 정해진 짝 · 계약 색은 R8 소유자(contract_status_visual)와 같다.
//   P5 같은 사건 = 같은 톤: 거절·취소·만료·무효는 neutral · '확인 필요'는 check · error 는 노쇼·결근만.
//   P6 배지 · 테두리형(미공개).
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/models/core/application_model.dart';
import 'package:ALfit/models/core/attendance_model.dart';
import 'package:ALfit/models/core/employment_contract_model.dart';
import 'package:ALfit/models/core/id_card_access_request_model.dart';
import 'package:ALfit/models/core/schedule_change_request_model.dart';
import 'package:ALfit/models/core/to_model.dart';
import 'package:ALfit/presentation/presentation.dart';
import 'package:ALfit/theme/app_colors.dart';
import 'package:ALfit/utils/contract_status_visual.dart';
import 'package:ALfit/utils/slot_status_util.dart';
import 'package:ALfit/widgets/common/styled_container.dart';

/// `class <name> { … static const String <ident> = '<value>'; … }` 의 상수 이름 → 값.
Map<String, String> _constsOf(String path, String className) {
  final src = File(path).readAsStringSync();
  final start = RegExp('(?:abstract\\s+)?class\\s+$className\\b[^{]*\\{').firstMatch(src);
  expect(start, isNotNull, reason: '$path 에 class $className 가 없다');
  var depth = 0;
  var end = start!.end - 1;
  for (var i = start.end - 1; i < src.length; i++) {
    if (src[i] == '{') depth++;
    if (src[i] == '}' && --depth == 0) {
      end = i;
      break;
    }
  }
  final body = src.substring(start.end, end);
  return {
    for (final m in RegExp(r"""static\s+const\s+(?:String\s+)?(\w+)\s*=\s*'([^']*)'\s*;""").allMatches(body))
      m.group(1)!: m.group(2)!,
  };
}

typedef S = StatusPresentations;

void main() {


  group('[A7] P1 상태 값 전수', () {
    test('P1a 지원 AppStatus — 지원 상태 8 은 application 표 · 퇴사 하위 상태는 resign 표', () {
      final c = _constsOf('lib/models/core/application_model.dart', 'AppStatus');
      const resignOnly = {'approved', 'autoApproved'};
      const renewal = {'renewalExtend', 'renewalTerminate'}; // 연장/종료 결정 — 상태 표시가 아니다(표시처 0)
      final appKeys = {
        for (final e in c.entries)
          if (!resignOnly.contains(e.key) && !renewal.contains(e.key)) e.value,
      };
      expect(appKeys, hasLength(8));
      expect(S.application.keys.toSet(), appKeys, reason: '새 AppStatus 상수는 표에 문구·색을 넣는다');
      for (final k in [AppStatus.pending, AppStatus.approved, AppStatus.autoApproved, AppStatus.rejected]) {
        expect(S.resign.containsKey(k), isTrue, reason: k);
      }
      expect(S.resign.keys.toSet().difference(c.values.toSet()), isEmpty);
      for (final k in S.applicationWorker.keys) {
        expect(S.application.containsKey(k), isTrue);
      }
    });

    test('P1b 근태 status* 전부 · 급여 wage* 전부(모델 원문 상수)', () {
      final c = _constsOf('lib/models/core/attendance_model.dart', 'AttendanceModel');
      final status = {for (final e in c.entries) if (e.key.startsWith('status')) e.value};
      final wage = {for (final e in c.entries) if (RegExp(r'^wage[A-Z]').hasMatch(e.key)) e.value};
      expect(status, hasLength(8));
      expect(wage, hasLength(4));
      expect(S.attendance.keys.toSet(), status);
      expect(S.wage.keys.toSet(), wage);
      expect(AttendanceModel.knownStatuses.every(S.attendance.containsKey), isTrue);
      for (final k in S.wageWorker.keys) {
        expect(S.wage.containsKey(k), isTrue);
      }
    });

    test('P1c 공고 TOStatus 전부(원문) · SlotDisplayStatus.values 전부', () {
      final c = _constsOf('lib/models/core/to_model.dart', 'TOStatus');
      expect(c.values.toSet(), hasLength(6));
      expect(S.posting.keys.toSet(), c.values.toSet());
      for (final s in SlotDisplayStatus.values) {
        expect(S.ofSlot(s).known, isTrue, reason: '$s');
      }
      expect(S.ofSlot(SlotDisplayStatus.recruiting), S.ofPosting(TOStatus.active));
      expect(S.ofSlot(SlotDisplayStatus.draft).outlined, isTrue);
    });

    test('P1d enum 전수 — 계약 · 신분증 열람 · 일정 변경 요청', () {
      expect(S.contract.keys.toSet(), ContractStatus.values.toSet());
      expect(S.idCardAccess.keys.toSet(), IdCardAccessStatus.values.toSet());
      expect(S.scheduleRequest.keys.toSet(), RequestStatus.values.toSet());
      for (final s in ContractStatus.values) {
        expect(S.ofContractRaw(s.value), S.ofContract(s), reason: s.value);
        expect(S.ofContractRaw(s.value, audience: StatusAudience.worker),
            S.ofContract(s, audience: StatusAudience.worker));
      }
    });

    test('P1e 모든 항목 — 문구 있음 · 짧은 문구 8자 이하 · 문장 아님', () {
      final all = <String, StatusPresentation>{
        for (final e in S.application.entries) 'app:${e.key}': e.value,
        for (final e in S.applicationWorker.entries) 'appW:${e.key}': e.value,
        for (final e in S.resign.entries) 'resign:${e.key}': e.value,
        for (final e in S.attendance.entries) 'att:${e.key}': e.value,
        for (final e in S.wage.entries) 'wage:${e.key}': e.value,
        for (final e in S.wageWorker.entries) 'wageW:${e.key}': e.value,
        for (final e in S.contract.entries) 'con:${e.key.name}': e.value,
        for (final e in S.contractWorker.entries) 'conW:${e.key.name}': e.value,
        for (final e in S.posting.entries) 'post:${e.key}': e.value,
        for (final e in S.idCardAccess.entries) 'id:${e.key.name}': e.value,
        for (final e in S.scheduleRequest.entries) 'req:${e.key.name}': e.value,
      };
      for (final e in all.entries) {
        final p = e.value;
        expect(p.label.trim(), isNotEmpty, reason: e.key);
        expect(p.short.length, lessThanOrEqualTo(8), reason: '${e.key} 짧은 문구 "${p.short}"');
        expect(p.label, isNot(matches(RegExp(r'[.!?]$|니다|어요|세요'))), reason: '${e.key} 상태 이름은 문장이 아니다');
        expect(p.known, isTrue);
      }
    });
  });

  group('[A7] P2 알 수 없는 값', () {
    test('P2a 지원·급여·공고·퇴사·계약 문자열 — 모름/null/빈 값 = 확인 필요(check)', () {
      for (final raw in [null, '', 'FOO', 'pending', 'confirmed ']) {
        for (final p in [
          S.ofApplication(raw),
          S.ofApplication(raw, audience: StatusAudience.worker),
          S.ofResign(raw == 'pending' ? 'approved' : raw),
          S.ofPosting(raw),
          S.ofContractRaw(raw),
        ]) {
          expect(p, StatusPresentation.unknown, reason: '$raw');
        }
      }
      for (final raw in [null, '', 'PENDING', 'paid']) {
        expect(S.ofWage(raw), StatusPresentation.unknown, reason: '$raw');
      }
      expect(StatusPresentation.unknown.label, '확인 필요');
      expect(StatusPresentation.unknown.tone, StatusTone.check);
      expect(StatusPresentation.unknown.known, isFalse);
    });

    test('P2b 근태 — 모름/null = 근태 확인 필요(결근으로 접지 않는다 · UNKNOWN-ATTENDANCE)', () {
      for (final raw in [null, '', 'ABSENT', 'checked_in']) {
        final p = S.ofAttendance(raw);
        expect(p.label, '근태 확인 필요', reason: '$raw');
        expect(p.tone, StatusTone.check);
        expect(p, isNot(S.ofAttendance(AttendanceModel.statusAbsent)));
      }
      expect(S.ofAttendance(AttendanceModel.displayStatusOfRaw(null)), S.ofAttendance('zzz'));
    });
  });

  group('[A7] P3 보는 사람', () {
    test('P3a 근로자 표에 없는 값은 관리자 표와 같다', () {
      for (final k in S.application.keys) {
        if (S.applicationWorker.containsKey(k)) continue;
        expect(S.ofApplication(k, audience: StatusAudience.worker), S.ofApplication(k), reason: k);
      }
      for (final k in S.wage.keys) {
        if (S.wageWorker.containsKey(k)) continue;
        expect(S.ofWage(k, audience: StatusAudience.worker), S.ofWage(k), reason: k);
      }
      for (final s in ContractStatus.values) {
        if (S.contractWorker.containsKey(s)) continue;
        expect(S.ofContract(s, audience: StatusAudience.worker), S.ofContract(s), reason: s.name);
      }
    });

    test('P3b 정해 둔 차이 — 계약 진행 중·근무 초대 brand · 지급 예정 · 서명 필요 warning', () {
      expect(S.ofApplication(AppStatus.contractPending, audience: StatusAudience.worker).label, '계약 진행 중');
      expect(S.ofApplication(AppStatus.contractPending, audience: StatusAudience.worker).tone, StatusTone.brand);
      expect(S.ofApplication(AppStatus.invited, audience: StatusAudience.worker).tone, StatusTone.brand);
      expect(S.ofWage(AttendanceModel.wageConfirmed, audience: StatusAudience.worker).label, '지급 예정');
      final sign = S.ofContract(ContractStatus.pendingWorker, audience: StatusAudience.worker);
      expect((sign.label, sign.tone), ('서명 필요', StatusTone.warning));
    });
  });

  group('[A7] P4 색 짝', () {
    test('P4a 톤 → AppColors 짝(글자 · 바탕 · 단색)', () {
      final want = <StatusTone, List<Color>>{
        StatusTone.success: [AppColors.successDark, AppColors.successBg, AppColors.success],
        StatusTone.warning: [AppColors.warningDark, AppColors.warningBg, AppColors.warning],
        StatusTone.error: [AppColors.errorDark, AppColors.errorBg, AppColors.error],
        StatusTone.check: [AppColors.purpleDark, AppColors.purpleBg, AppColors.purple],
        StatusTone.brand: [AppColors.brand, AppColors.brandSurface, AppColors.brand],
        StatusTone.info: [AppColors.infoDeep, AppColors.infoBg, AppColors.info],
        StatusTone.scheduled: [AppColors.scheduledDark, AppColors.scheduledBg, AppColors.scheduled],
        StatusTone.neutral: [AppColors.textSecondary, AppColors.grey100, AppColors.grey500],
      };
      expect(want.keys.toSet(), StatusTone.values.toSet());
      for (final t in StatusTone.values) {
        final c = t.colors;
        expect([c.fg, c.bg, c.solid], want[t], reason: t.name);
        expect(c.fg, isNot(c.bg));
      }
    });

    test('P4b 계약 색 = R8 소유자(ContractStatusVisual.badgeColors) 와 같다', () {
      for (final s in ContractStatus.values) {
        final p = S.ofContract(s);
        expect((fg: p.fg, bg: p.bg), s.badgeColors, reason: s.name);
        expect(p.label, s.label, reason: '관리자 문구 = 모델 ContractStatusX.label');
      }
    });
  });

  group('[A7] P5 같은 사건 = 같은 톤', () {
    final every = <StatusPresentation>[
      ...S.application.values, ...S.applicationWorker.values, ...S.resign.values, ...S.attendance.values,
      ...S.wage.values, ...S.wageWorker.values, ...S.contract.values, ...S.contractWorker.values,
      ...S.posting.values, ...S.idCardAccess.values, ...S.scheduleRequest.values,
    ];
    test('P5a 거절·취소·만료·무효·폐기 = neutral · 확인 필요/미확인 = check · error 는 노쇼·결근만', () {
      for (final p in every) {
        if (RegExp(r'거절|취소|만료|무효|폐기|마감').hasMatch(p.label)) {
          expect(p.tone, StatusTone.neutral, reason: p.label);
        }
        if (RegExp(r'확인 필요|미확인').hasMatch(p.label)) expect(p.tone, StatusTone.check, reason: p.label);
        if (p.tone == StatusTone.error) expect(p.label, anyOf('노쇼', '결근'));
      }
    });

    test('P5b 같은 문구는 같은 톤(도메인이 달라도)', () {
      final byLabel = <String, Set<StatusTone>>{};
      for (final p in every) {
        (byLabel[p.short] ??= {}).add(p.tone);
      }
      byLabel.forEach((l, tones) => expect(tones, hasLength(1), reason: '"$l" 이 톤 $tones'));
    });
  });

  group('[A7] P6 그리기', () {
    testWidgets('P6a badge = 공통 StatusBadge(짧은 문구·글자/바탕 짝·아이콘)', (t) async {
      final p = S.ofApplication(AppStatus.confirmed);
      final w = p.badge() as StatusBadge;
      expect((w.label, w.textColor, w.backgroundColor, w.icon), ('확정', AppColors.successDark, AppColors.successBg, Icons.check_circle));
      final long = S.ofResign(AppStatus.pending).badge(shortLabel: false, withIcon: false) as StatusBadge;
      expect((long.label, long.icon), ('퇴사 승인 대기 중', null));
      await t.pumpWidget(MaterialApp(home: Scaffold(body: p.badge())));
      expect(find.text('확정'), findsOneWidget);
    });

    test('P6b 미공개 = 테두리형(바탕 투명)', () {
      final d = S.ofPosting(TOStatus.draft);
      expect(d.bg, Colors.transparent);
      expect(d.fg, AppColors.textSecondary);
      expect(S.ofPosting(TOStatus.closed).bg, AppColors.grey100);
    });
  });
}
