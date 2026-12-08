// test/simulation/trust_noshow_simulation_test.dart
//
// 신뢰도 규칙·노쇼 제재 시뮬레이션
//
// [R7-FS-1 A] 이 파일의 절반은 **신뢰도 점수 공식**을 재고 있었다
//   (SIM-A~F·I·J·M: 기준점 60, 경험 가산, 평판 기여, 누진 감점, 페르소나,
//   공식 일관성, 배지 자격 점수 …). 그 체계는 제품에서 폐기됐다([5A.2A])
//   — `TrustScoreHelper`, `UserModel.storedTrustScore`, `trustScore` getter가
//   모두 사라졌다. 그래서 이 파일은 **컴파일되지 않고 있었다.**
//
//   폐기된 공식을 되살리지 않는다. 살아 있는 것만 남긴다:
//     · SIM-G  관리자가 설정하는 신뢰도 **규칙**(TrustSettingsModel) — 그대로
//     · SIM-H  기본 배지 구성 — [BADGE1 · 2026-12-08] BadgeModel 삭제(배지 수여 writer 0)로 걷어 냄
//     · SIM-K  재시작 프로그램의 쿨다운 — 점수 리셋 셀 2개만 걷어냄
//     · SIM-L  이용 제한 — **현재 규칙으로 옮김**(아래 설명)
//     · SIM-N  점수 폐기 뒤 노쇼를 실제로 막는 자리 (새로 추가)
//
//   폐기 유지 자체는 `test/utils/trust_score_helper_test.dart` 가 지킨다.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ALfit/models/core/user_model.dart';
import 'package:ALfit/models/settings/trust_settings_model.dart';
import '../support/server_source.dart';

// ── 최소 UserModel 헬퍼 ───────────────────────────────────────────
//   점수 입력(avg/rc/rr/stored)은 걷어냈다 — 판정에 쓰이지 않는다.
UserModel _u({
  int days = 0,
  int ns = 0,
  int recentNs = 0,
  int late = 0,
  DateTime? restrictedUntil,
}) =>
    UserModel(
      uid: 'sim-user',
      username: 'sim',
      name: '시뮬',
      email: 'sim@test.com',
      role: UserRole.USER,
      totalWorkDays: days,
      noShowCount: ns,
      recentNoShowCount: recentNs,
      lateCount: late,
      restrictedUntil: restrictedUntil,
    );

// ── TrustSettingsModel.getNoshowPenalty 검증용 ────────────────────
int _penalty(int count) => TrustSettingsModel.defaults().getNoshowPenalty(count);

String _cf() => readRepoSource('functions/src/index.ts')
    .replaceAll('\r\n', '\n');

void main() {
  // ═══════════════════════════════════════════════════════════
  // SIM-G: TrustSettingsModel 검증
  // ═══════════════════════════════════════════════════════════
  group('SIM-G. TrustSettingsModel 검증', () {
    final settings = TrustSettingsModel.defaults();

    test('G-01: startScore=60', () => expect(settings.startScore, 60));
    test('G-02: maxScore=100', () => expect(settings.maxScore, 100));
    test('G-03: getNoshowPenalty(1) == -5', () => expect(_penalty(1), -5));
    test('G-04: getNoshowPenalty(2) == -8', () => expect(_penalty(2), -8));
    test('G-05: getNoshowPenalty(3) == -10', () => expect(_penalty(3), -10));
    test('G-06: getNoshowPenalty(4) == -10 (3+ 동일)', () => expect(_penalty(4), -10));
    test('G-07: getNoshowPenalty(99) == -10', () => expect(_penalty(99), -10));
    test('G-08: work_complete 규칙 존재', () {
      expect(
        settings.increaseRules.any((r) => r.type == 'work_complete'),
        isTrue,
      );
    });
    test('G-09: late 규칙 존재', () {
      expect(settings.decreaseRules.any((r) => r.type == 'late'), isTrue);
    });
    test('G-10: restartProgram.cooldownDays=60', () {
      expect(settings.restartProgram.cooldownDays, 60);
    });
    test('G-11: restartProgram.resetScore=50', () {
      expect(settings.restartProgram.resetScore, 50);
    });
    test('G-12: fromMap(toMap()) 직렬화 왕복 일치', () {
      final map = settings.toMap();
      final restored = TrustSettingsModel.fromMap(map);
      expect(restored.startScore, settings.startScore);
      expect(restored.maxScore, settings.maxScore);
      expect(restored.restartProgram.cooldownDays, settings.restartProgram.cooldownDays);
      expect(restored.increaseRules.length, settings.increaseRules.length);
      expect(restored.decreaseRules.length, settings.decreaseRules.length);
    });
  });

  // ═══════════════════════════════════════════════════════════

  // ═══════════════════════════════════════════════════════════
  // SIM-K: 재시작 프로그램 시뮬레이션
  // ═══════════════════════════════════════════════════════════
  group('SIM-K. 재시작 프로그램', () {
    final settings = TrustSettingsModel.defaults();

    test('K-01: 쿨다운 기간 60일', () {
      expect(settings.restartProgram.cooldownDays, 60);
    });
    test('K-02: 리셋 점수 50점', () {
      expect(settings.restartProgram.resetScore, 50);
    });
    // [R7-FS-1 A] K-03·K-04 는 `storedTrustScore` / `trustScore` getter 로
    //   점수 리셋을 재었다 — 둘 다 제품에서 사라졌다. 걷어낸다.
    //   설정값(K-01·K-02)은 관리자 화면이 아직 보여 주므로 남긴다.
    test('K-05: 쿨다운 중 재신청 불가 (60일 전)', () {
      final lastRestart = DateTime.now().subtract(const Duration(days: 30));
      final cooldownEnd = lastRestart
          .add(Duration(days: settings.restartProgram.cooldownDays));
      expect(cooldownEnd.isAfter(DateTime.now()), isTrue);
    });
    test('K-06: 쿨다운 완료 후 재신청 가능 (61일 후)', () {
      final lastRestart = DateTime.now().subtract(const Duration(days: 61));
      final cooldownEnd = lastRestart
          .add(Duration(days: settings.restartProgram.cooldownDays));
      expect(cooldownEnd.isBefore(DateTime.now()), isTrue);
    });
  });

  // ═══════════════════════════════════════════════════════════
  // SIM-L: 이용 제한 — 현재 규칙
  // ═══════════════════════════════════════════════════════════
  //
  // [R7-FS-1 A] 예전 SIM-L 은 이 파일이 직접 적어 둔 사다리
  //   (1회 3일 / 2회 7일 / 3회 30일 / 4회+ 영구)를 자기 자신에게 되물었다.
  //   **그 사다리는 이미 제품과 다르다.** 현재 규칙은 CF 의
  //   `_compute90dRestriction` 하나이고 — 최근 90일 노쇼가 3회 미만이면
  //   제한 없음, 3회 이상이면 **1일 고정** — 모델 주석도 그렇게 적고 있다.
  //   복제본을 지우고 실제 규칙과 그것을 읽는 판정을 잰다.
  group('SIM-L. 이용 제한 (최근 90일 3회 → 1일)', () {
    test('L-01: 서버 규칙은 90일 창 · 3회 문턱 · 1일 고정이다', () {
      final cf = _cf();
      final i = cf.indexOf('function _compute90dRestriction(');
      expect(i, greaterThan(-1));
      final fn = cf.substring(i, i + 700);
      expect(fn.contains('90 * 24 * 60 * 60 * 1000'), isTrue, reason: '90일 창');
      expect(fn.contains('if (recent < 3) return null;'), isTrue, reason: '3회 문턱');
      expect(fn.contains('Date.now() + 24 * 60 * 60 * 1000'), isTrue,
          reason: '1일 고정');
    });

    test('L-02: 카운트가 문턱 미만이면 제한을 만들지 않는다', () {
      // 노쇼가 있다는 사실만으로 제재가 생기지 않는다 —
      // 제재 시각은 서버만 쓴다(클라이언트 차단 필드).
      expect(_u(ns: 2, recentNs: 2).isRestricted, isFalse);
    });

    test('L-03: 제재 시각이 미래면 제한 중이다', () {
      final u = _u(
          recentNs: 3,
          restrictedUntil: DateTime.now().add(const Duration(days: 1)));
      expect(u.isRestricted, isTrue);
    });

    test('L-04: 만료된 제한은 자동으로 풀린다', () {
      final u = _u(
          recentNs: 3,
          restrictedUntil: DateTime.now().subtract(const Duration(seconds: 1)));
      expect(u.isRestricted, isFalse);
    });

    test('L-05: 영구 제한 표식(year 9999)은 관리자 조치다 — 풀리지 않는다', () {
      // 노쇼 누적이 만드는 1일 제재와 다른 축이다(슈퍼관리자 화면이
      // 9999 를 "영구" 로 읽는다).
      expect(_u(restrictedUntil: DateTime(9999, 12, 31)).isRestricted, isTrue);
    });
  });

  // ═══════════════════════════════════════════════════════════
  // SIM-N: 점수를 지운 뒤, 노쇼는 어디서 막히는가
  // ═══════════════════════════════════════════════════════════
  group('SIM-N. 노쇼 카운터의 소유자', () {
    // [NS-LEDGER] 90일 배열 재계산([FIX-90D-RECALC])은 원장 파생으로 바뀌었다 — 같은 불변조건을 현재 구조로 본다.
    test('N-01: 최근 카운터는 서버가 갱신한다 — 클라이언트 쓰기 금지 필드다', () {
      final cf = _cf();
      expect(cf.contains('recentNoShowCount: d.recent,'), isTrue,
          reason: '최근 카운터는 원장(srvDeriveFromLedger)에서 서버가 파생한다');
      expect(
          cf.contains('noShowCount·restrictedUntil은 CF Admin SDK 전용 필드'),
          isTrue,
          reason: '규칙에서 클라이언트 쓰기를 막는다는 기록');
      final rules = readRepoSource('firestore.rules');
      expect(rules.contains("'noShowDates', 'recentNoShowCount', 'restrictionParts',"), isTrue,
          reason: '규칙이 클라이언트의 최근 카운터 쓰기를 막는다');
    });

    test('N-02: 노쇼 취소는 원장에서 그 건을 지우고 다시 파생한다 — 단순 감산이 아니다', () {
      // 경계가 지나면 저장된 카운터가 실제보다 커져 제재가 잘못 남는다.
      final cf = _cf();
      final off = cf.substring(cf.indexOf('되돌림 skip — 이 근무가 trigger 소유자로'));
      final block = off.substring(0, off.indexOf('if (userUpdates) {'));
      expect(block.contains('if (nsLedgerKey) delete newLedger[nsLedgerKey];'), isTrue);
      // [서버 병합 2026-11-26 갱신] 원장 helper 가 배포판 3-인자(add/add-at-event/remove)로 교체됐다(merge_report_1 §2.1).
      //   의도 그대로 — 그 건을 지운 원장에서 다시 파생한다 · 제거 경로이므로 모드 "remove" 까지 고정한다.
      expect(block.contains('userUpdates = srvLedgerUserUpdates(userData, newLedger, "remove");'), isTrue);
      expect(RegExp(r'recentNoShowCount\s*-\s*1|currentNoShowCount\s*-\s*1').hasMatch(block), isFalse,
          reason: '저장 카운터에서 1을 빼지 않는다');
    });
  });
}
