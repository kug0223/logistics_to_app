// 지원자 처리 용어 정렬 (AHF-02 / AHF-03)
//
// 첫 지원자를 확정하는 30초 동안 관리자는 같은 한 사람, 같은 한 행동을
// 여러 이름으로 만났다.
//   PENDING : '지원'(상단 요약) / '대기'(그룹 배지) / '대기 중'(섹션 헤더)
//   확정    : 버튼 '승인' → 확인 제목 '확정' → 토스트 '승인되었습니다'
//   그리고 WorkApplicantsDialog는 전부 '승인'이었다.
//
// canonical:
//   PENDING = '지원'  — 아직 처리하지 않은 지원. 관리자가 보류한 상태가 아니다.
//                      제품에 그런 lifecycle(WAITING/보류)이 없으므로
//                      '대기'는 없는 상태를 암시한다.
//   확정 행동 = '확정' — 지원 = 관심, 확정 = 약속.
//
// INVITED는 두 dialog 어디에도 표시되지 않으므로(아래 AHV-2x)
// pendingApps를 '지원'으로 부르는 것이 정확하다.
//
// 두 dialog는 Firebase 서비스를 필드로 즉시 보유해 widget test가 불가능하다.
// 사용자 문구 계약은 소스(주석·debugPrint 제외)로 검증한다.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/models/core/application_model.dart';
import 'package:ALfit/models/core/employment_contract_model.dart' show ContractStatus;
import 'package:ALfit/presentation/status_tables.dart';
import 'support/app_source.dart';

const _day = 'lib/screens/business_admin/dialogs/day_applicants_dialog.dart';
const _work = 'lib/screens/business_admin/dialogs/work_applicants_dialog.dart';

String _source(String p) {
  final f = File(p);
  expect(f.existsSync(), true, reason: '$p 를 찾지 못함');
  return readAppSource(p); // 나눈 파일(part)까지 이어 읽는다(R4-T1)
}

/// 사용자에게 보이는 문구만 본다.
///
/// 제외 대상:
///   · 주석 — 설명에 옛 용어가 등장한다
///   · debugPrint — 로그
///   · Exception(...) — 내부 예외 메시지. catch 쪽이 일반 문구를 보여주므로
///     사용자에게 이 문자열이 그대로 노출되지 않는다(§9 내부는 변경 대상 아님).
String _copyOf(String p) {
  final lines = _source(p)
      .split('\n')
      .where((l) => !l.trimLeft().startsWith('//'))
      .where((l) => !l.contains('debugPrint('))
      .where((l) => !l.contains('Exception('))
      .join('\n');
  return RegExp(r"'(?:[^'\\\n]|\\.)*'")
      .allMatches(lines)
      .map((m) => m.group(0)!)
      .join('\n');
}

void main() {
  // ── AHF-02 PENDING 용어 ─────────────────────────────────────────
  group('AHV-0x PENDING은 한 단어로 부른다', () {
    test('AHV-01 "대기"로 지원자 수를 세는 문구가 없다', () {
      // '서명대기'(계약 서명 대기)와 '계약 대기 상태'(CONTRACT_PENDING 설명)는
      // 다른 개념이므로 카운트 라벨만 검사한다.
      final countLabel = RegExp(r"'대기( 중)?[ (]");
      for (final p in const [_day, _work]) {
        final hits = _copyOf(p)
            .split('\n')
            .where((l) => countLabel.hasMatch(l))
            .toList();
        expect(hits, isEmpty, reason: '$p 에 대기 계열 카운트 라벨 잔존: $hits');
      }
    });

    test('AHV-02 두 dialog 모두 "지원"으로 센다', () {
      expect(_copyOf(_day).contains(r"'지원 $totalPending'"), true);
      expect(_copyOf(_work).contains("'지원'"), true);
    });

    test('AHV-03 별개 개념인 "서명 대기"는 유지된다', () {
      // 계약 서명 대기는 PENDING이 아니다 — 함께 쓸어내면 안 된다.
      // [R6-A J31 · A7 §5-14] 문구는 계약 표(관리자) 짧은 문구 '서명 대기'로 옮겼다 — 화면은 표에 위임한다.
      //   뜻 같음: 두 화면 모두 근무자 서명 대기를 계약 표 값으로 낸다 + 표 값이 '서명 대기'(지원 PENDING 의 '대기 중'과 다른 말).
      expect(StatusPresentations.ofContract(ContractStatus.pendingWorker).short, '서명 대기');
      expect(StatusPresentations.ofApplication(AppStatus.pending).short, isNot('서명 대기'));
      expect(_source(_day).contains('StatusPresentations.ofContract(ContractStatus.pendingWorker)'), true,
          reason: '$_day 서명 대기 소실');
      expect(_source(_work).contains('StatusPresentations.ofContractRaw(status)'), true,
          reason: '$_work 서명 대기 소실');
      expect(_source(_work).contains("case 'pending_worker':"), true, reason: '$_work 서명 대기 갈래 소실');
    });

    test('AHV-04 확정 결과(계약서 작성으로 이어짐) 설명은 유지된다', () {
      // 확정의 결과가 CONTRACT_PENDING임을 알리는 문구(§8).
      // [12-07 COPY C7] 앞줄 '계약 대기 상태로 변경하시겠습니까? 이후 계약서를 직접 작성·서명해야 합니다'는
      //   바로 뒤 줄('확정하면 바로 계약서 작성으로 이어지고…')과 같은 말이라 '확정할까요?'로 줄였다 — 뜻은 뒤 줄이 지킨다.
      final c = _copyOf(_day);
      expect(c.contains('확정할까요?'), true);
      expect(c.contains('확정하면 바로 계약서 작성으로 이어지고'), true);
    });
  });

  // ── AHF-03 확정 용어 ────────────────────────────────────────────
  group('AHV-1x 확정 행동은 한 단어로 부른다', () {
    test('AHV-10 사용자 문구에 "승인"이 남지 않았다', () {
      for (final p in const [_day, _work]) {
        final hits = _copyOf(p)
            .split('\n')
            .where((l) => l.contains('승인'))
            .toList();
        expect(hits, isEmpty, reason: '$p 에 승인 잔존: $hits');
      }
    });

    test('AHV-11 두 dialog의 확정 버튼이 같은 단어다', () {
      expect(_copyOf(_day).contains("'확정'"), true);
      expect(_copyOf(_work).contains("'확정'"), true);
    });

    test('AHV-12 성공 피드백이 확정으로 통일됐다', () {
      expect(
          _copyOf(_day).contains("'확정되었습니다. 계약서를 작성해 주세요.'"), true);
      expect(_copyOf(_work).contains('님이 확정되었습니다. 계약서를 작성해 주세요.'), true);
    });

    test('AHV-13 일괄 처리도 확정으로 통일됐다', () {
      final c = _copyOf(_day);
      expect(c.contains("'일괄 확정'"), true);
      expect(c.contains("'일괄 승인'"), false);
    });

    test('AHV-14 내부 식별자는 바꾸지 않았다', () {
      // 함수명·enum·주석은 대상이 아니다(§9).
      final s = _source(_day);
      expect(s.contains('_batchApprove'), true);
      expect(s.contains('_approveApp'), true);
      expect(_source(_work).contains('canApproveWithContract'), true);
    });
  });

  // ── §2 INVITED 분류 (display contract 고정) ─────────────────────
  group('AHV-2x INVITED는 관리자 지원자 목록에 표시되지 않는다', () {
    test('AHV-20 INVITED는 별개 status다', () {
      expect(AppStatus.invited, 'INVITED');
      expect(AppStatus.pending, 'PENDING');
      expect(AppStatus.invited == AppStatus.pending, false);
    });

    // [SYSTEM-INTEGRATION-R2.2] 이 계약의 트리거 조건이 실제로 발생했다.
    //
    //   원래 이 테스트는 "INVITED를 다루기 시작했다 — 라벨 재검토 필요"라는
    //   가드였다. INVITED를 영원히 숨기라는 뜻이 아니라, 숨어 있는 동안에는
    //   pendingApps를 '지원'이라고 불러도 정확하다는 조건부 계약이었다.
    //
    //   R2.2에서 DayApplicantsDialog가 초대 현황을 보여주기 시작했다 —
    //   초대를 보낸 관리자가 그 결과를 볼 곳이 어디에도 없었기 때문이다.
    //   그래서 요구받은 대로 라벨을 재검토했고, 둘을 합치지 않았다:
    //     지원 N   = 지원자가 표시한 관심 (PENDING)
    //     초대 N   = 관리자가 먼저 보낸 제안 (INVITED)
    //
    //   WorkApplicantsDialog는 아직 초대를 다루지 않으므로 그대로 둔다.
    test('AHV-21 INVITED를 다루는 화면은 지원과 라벨을 분리한다', () {
      // [E2-INVITED-SEAT · E1-W3] 업무별 창도 INVITED 를 다루기 시작했다
      //   (초대 행 · 미확인 초대 재조회 판정). 요구된 대로 라벨을 재검토했고
      //   Day 와 같은 원칙으로 합치지 않았다 — 지원(PENDING)과 초대(INVITED)를
      //   따로 센다.
      final work = _source(_work).replaceAll(RegExp(r'\s+'), ' ');
      if (_source(_work).contains('AppStatus.invited')) {
        expect(work.contains("_buildStatItem(context, '지원', pendingCount,"), true,
            reason: '업무별 창의 지원 수가 사라졌다');
        expect(work.contains("_buildStatItem(context, '초대', _invites.length,"), true,
            reason: '초대를 다루면서 그것을 초대라고 부르지 않았다');
        expect(work.contains("_buildSectionHeader( context, '초대', _invites.length, AppColors.infoDark)"), true,
            reason: '초대 섹션 머리말');
      }

      final day = _source(_day);
      if (!day.contains('AppStatus.invited')) return; // 아직 안 다루면 계약 없음
      final copy = _copyOf(_day);
      expect(copy.contains(r"'초대 중 (${outstanding.length}명)'"), true,
          reason: '초대를 다루면서 그것을 초대라고 부르지 않았다');
      // [R2.2.1] 세는 대상은 INVITED 전체가 아니라 **지금 수락될 수 있는** 초대다.
      //   자리가 찬 초대까지 세면 관리자는 오지 않을 응답을 기다린다.
      expect(copy.contains(r"'초대 ${g.activeInvites.length}'"), true);
      expect(copy.contains(r"'지원 $pending'"), true,
          reason: '지원과 초대가 한 숫자로 합쳐지면 더 초대해야 하는지 알 수 없다');
    });

    test('AHV-22 pending 목록은 PENDING만 담는다', () {
      expect(
          _source(_work).contains('status == AppStatus.pending'), true);
      // Day는 서비스 레이어에서 필터한다
      final svc = _source('lib/services/firestore/application_firestore.dart');
      expect(svc.contains('app.status == AppStatus.pending'), true);
    });
  });

  // ── 범위 불변식 ─────────────────────────────────────────────────
  group('AHV-3x 표현만 바꿨다', () {
    test('AHV-30 거절 흐름 무변경', () {
      expect(_copyOf(_day).contains("'지원 거절'"), true);
      expect(_copyOf(_day).contains('거절 사유를 선택해주세요'), true);
      expect(_copyOf(_work).contains("'거절'"), true);
    });

    test('AHV-31 정원 초과 차단 문구 유지', () {
      expect(_copyOf(_day).contains('정원이 초과되어 확정할 수 없습니다'), true);
    });

    test('AHV-32 처리 후 전체 재조회 유지', () {
      final s = _source(_day);
      expect('await _load();'.allMatches(s).length >= 5, true,
          reason: 'reload semantics가 줄었다');
    });

    test('AHV-33 초대 CTA 문구·정원 계산 무변경', () {
      final s = _source(_day);
      expect(s.contains(r"'근무 초대 ($shortage명 부족)'"), true);
      expect(s.contains('isPendingSufficient'), true);
      // shortage 공식: Σ max(required - confirmed(active), 0)
      //
      // [R2.4] 식은 그대로고 **계산 위치**만 한 곳으로 모였다. 통계 스트립·CTA·
      //   초대 방법 시트가 각자 계산해 같은 다이얼로그 안에서 숫자가 갈라졌다.
      //
      // [R7-P1-3] 그 한 곳이 이제 다이얼로그 바깥이다. WorkApplicantsDialog가
      //   같은 모집 단위를 다른 문으로 열면서 부족을 아예 말하지 않았기 때문에,
      //   식을 `staffingShortageOf`로 올리고 양쪽이 그것만 쓰게 했다.
      expect(s.contains('int get shortage =>'), true);
      expect(s.contains('staffingShortageOf('), true);
      expect(s.contains('!a.isStaffingReleased'), true);

      // 식 자체는 여전히 한 벌이다 — 옮겨 간 곳에 있다.
      final canon = _source('lib/models/ui/invite_capacity_state.dart');
      expect(canon.contains('final n = requiredCount - seatedConfirmed;'), true);
    });

    test('AHV-34 노쇼 배지 무변경 (AHF-07 제외)', () {
      expect(_copyOf(_day).contains(r'최근 90일 노쇼 $count회'), true);
    });

    test('AHV-35 정렬/필터·필요 인원을 추가하지 않았다', () {
      // AHF-04 / AHF-05 는 이번 범위 밖이다.
      final s = _source(_day);
      for (final banned in const ['_sortBy', '_filterBy', 'SortOption']) {
        expect(s.contains(banned), false, reason: '$banned 가 추가됐다');
      }
    });
  });
}
