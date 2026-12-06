// [LIFECYCLE-ACTUAL-WORK-INTEGRITY-R0/R0.1] 고용관계의 끝 ≠ 일한 적 없음
//
// 이 파일이 고정하는 것:
//
//   INV-1  실근무 경계는 정의가 하나다 (lifecycle용 사본 금지)
//   INV-2  판정과 쓰기가 같은 트랜잭션 안에 있다 (stale batch 금지)
//   INV-3  일괄 writer 전부가 그 경계를 지난다
//   INV-4  보존한 건은 좌석·근태도 건드리지 않는다
//   INV-5  모르면 보존한다 (ERROR ≠ ZERO)
//   INV-6  NO_SHOW/ABSENT는 여전히 실근무가 아니다
//   INV-7  미래 확정 취소는 계속 가능하다

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'support/server_source.dart';

String _src(String p) {
  final f = File(p);
  if (!f.existsSync()) throw StateError('$p 를 찾지 못함');
  return readRepoSource(p);
}

String _codeOf(String b) =>
    b.split('\n').where((l) => !l.trimLeft().startsWith('//')).join('\n');

String _flat(String b) => b.replaceAll(RegExp(r'\s+'), ' ');

String _sliceOf(String raw, String from, String to) {
  final a = raw.indexOf(from);
  if (a < 0) throw StateError('$from 를 찾지 못함');
  final b = raw.indexOf(to, a + from.length);
  if (b < 0) throw StateError('$to 를 찾지 못함');
  return raw.substring(a, b);
}

const _cfPath = 'functions/src/index.ts';

void main() {
  final cfRaw = _src(_cfPath);
  final cf = _codeOf(cfRaw);

  final one = _flat(_codeOf(_sliceOf(cfRaw,
      'async function srvLifecycleCancelOne(', 'return "canceled";')));
  // [R7-P4.4E.11A.3 갱신] 반환에 `failed` 가 더해졌다(판정 실패 id —
  //   `preserved` 분류는 그대로 두고 추가 신호만 준다). slice 끝 anchor 만
  //   현재 모양으로 맞춘다. 이 파일이 고정하는 실근무 보존 계약은 불변이다.
  final bulk = _flat(_codeOf(_sliceOf(cfRaw,
      'async function srvLifecycleCancelBulk(',
      'return {canceled, preserved, skipped, failed};')));

  group('INV-1 — 경계의 정의는 하나다 (§5)', () {
    test('01 R5.3E.1 판정 함수를 그대로 쓴다', () {
      expect(one, contains('srvActualWorkReasonOf(s.data())'));
      expect(one, contains('srvActualWorkAttendanceRefs(doc.id, doc.data())'));
      // lifecycle 전용 사본을 만들지 않았다.
      expect(cf, isNot(contains('lifecycleHasWorked')));
      expect(cf, isNot(contains('srvLifecycleActualWork')));
    });

    test('02 순서가 그대로다 — 비근무 terminal이 먼저 (§6)', () {
      final r = _codeOf(_sliceOf(cfRaw,
          'function srvActualWorkReasonOf(', '\n}'));
      final nonWork = r.indexOf('ATTENDANCE_NON_WORK_STATUSES.includes(st)');
      final checkIn = r.indexOf('attData["checkIn"] != null');
      final wage = r.indexOf('WAGE_SETTLEMENT_STARTED_STATUSES.includes(ws)');
      expect(nonWork, greaterThan(0));
      expect(nonWork, lessThan(checkIn));
      expect(checkIn, lessThan(wage));
    });

    test('03 정산 개시 어휘가 그대로다', () {
      expect(cf, contains(
          'const WAGE_SETTLEMENT_STARTED_STATUSES = ["calculated", "confirmed", "transferred"];'));
      expect(cf, contains(
          'const ATTENDANCE_NON_WORK_STATUSES = ["absent", "NO_SHOW", "NO_SHOW_REVIEW"];'));
    });
  });

  group('INV-2 — 판정과 쓰기가 같은 경계 안 (§2·§3·§4)', () {
    test('04 취소가 트랜잭션 안에서 일어난다', () {
      expect(one, contains('return db.runTransaction(async (tx) => {'));
      expect(one, contains('tx.update(doc.ref, cancelData);'));
    });

    test('05 트랜잭션이 지원서를 fresh로 다시 읽는다', () {
      expect(one, contains('const fresh = await tx.get(doc.ref);'));
      expect(one, contains('if (!allowedStatuses.includes(st)) return "skipped";'));
    });

    test('06 트랜잭션이 attendance도 읽는다 — 체크인과 직렬화된다', () {
      expect(one, contains('const snaps = await Promise.all(refs.map((r) => tx.get(r)));'));
      // 읽기 순서: 지원서 → attendance → 쓰기. Firestore는 쓰기 뒤 읽기를 막는다.
      final freshAt = one.indexOf('tx.get(doc.ref)');
      final attAt = one.indexOf('refs.map((r) => tx.get(r))');
      final writeAt = one.indexOf('tx.update(doc.ref, cancelData)');
      expect(freshAt, lessThan(attAt));
      expect(attAt, lessThan(writeAt));
    });

    test('07 ref 확보는 트랜잭션 밖 — 결정적 id가 포함된다', () {
      // 쿼리는 트랜잭션에서 쓸 수 없다. 그래서 ref만 밖에서 모은다.
      final refsAt = one.indexOf('srvActualWorkAttendanceRefs');
      final txAt = one.indexOf('db.runTransaction');
      expect(refsAt, lessThan(txAt));
      // 결정적 id — 아직 없는 오늘 체크인 문서도 읽는다.
      final refs = _flat(_codeOf(_sliceOf(cfRaw,
          'async function srvActualWorkAttendanceRefs(', 'return [...byId.values()];')));
      expect(refs, contains(r'${applicationId}_${kstDateStr(Date.now())}'));
    });

    test('08 stale batch 경로가 남아 있지 않다 (§1)', () {
      // R0의 "먼저 판정하고 나중에 batch" helper는 사라졌다.
      expect(cf, isNot(contains('srvPartitionLifecycleCancelable')));
      // lifecycle 취소를 batch.update로 직접 쓰는 확정 계열 경로도 없다.
      final f = _flat(cf);
      for (final banned in [
        'batch.update(appDoc.ref, { status: "CANCELED", cancelReason: "BUSINESS_DEACTIVATED"',
        'appBatch.update(doc.ref, { status: "CANCELED", cancelReason: "BUSINESS_DELETED"',
      ]) {
        expect(f, isNot(contains(banned)), reason: banned);
      }
    });
  });

  group('INV-3 — 일괄 writer 전부가 경계를 지난다 (§1)', () {
    test('09 계정 탈퇴', () {
      final f = _flat(_codeOf(_sliceOf(cfRaw,
          'export const callableDeleteAccountApplications', 'return {')));
      expect(f, contains('const delReport = await srvLifecycleCancelBulk('));
      expect(f, contains('[...contractSnap.docs, ...confirmedSnap.docs],'));
      expect(f, contains('const allAppDocs = [...pendingSnap.docs, ...delReport.canceled];'));
    });

    // [ARCHIVE-CASCADE-PAGINATION] 공고별 루프·잔여 CONFIRMED 경로는 사업장 전체 id 페이지 한 벌
    //   (srvRunBusinessArchiveCascade)로 합쳐졌다 — 같은 helper 를 같은 경계로 지난다.
    test('10 사업장 비활성화 — 확정 계열(계약 대기·확정) 페이지 처리', () {
      expect(cf, contains('for (const st of ["CONTRACT_PENDING", "CONFIRMED"]) {'));
      expect(cf, contains('const rep = await srvLifecycleCancelBulk(srvNotStartedOnly(docs), {'));
      expect(cf, contains('c.commitmentsCanceled += rep.canceled.length;'));
    });

    test('11 사업장 비활성화 — 예정 시작 전 건만 넘기고, 판정 실패는 실패로 센다', () {
      // [BUSINESS-ARCHIVE] 운영 종료는 예정 시작 전 건만 넘긴다 — 같은 경계(helper)는 그대로 지난다.
      expect(cf, contains('srvLifecycleCancelBulk(srvNotStartedOnly(docs),'));
      expect(cf, contains('c.failures += rep.failed.length;'));
    });

    test('12 사업장 삭제', () {
      expect(cf, contains('const bizDelReport = await srvLifecycleCancelBulk(appsSnap.docs, {'));
    });

    test('13 공고 삭제', () {
      // [판정294 F294-DEL-01] 공고 삭제는 srvLifecycleCancelBulk(취소 선커밋) 대신 지원서별 한 거래(srvPostingCleanupAll)로
      //   취소·열람권 회수·계약 무효를 같이 한다. 실근무 경계는 그 거래 안에서 지킨다 — 경계 판정이 모든 쓰기보다 앞이다.
      final del = _flat(_codeOf(_sliceOf(cfRaw, 'export const callableDeleteTO =', 'export const callableCloseSlots =')));
      expect(del, contains('const toDelOutcomes = await srvPostingCleanupAll(callerUid, toDelRefs, {'));
      expect(del, contains('preserveActualWork: true,'));
      final commit = _flat(_codeOf(_sliceOf(cfRaw, 'async function srvPostingCleanupCommit(', 'async function srvPostingCleanupAll(')));
      // 확정 계열만 실근무 판정 대상 — PENDING/INVITED는 약속이 아니다.
      expect(commit, contains('if (active && CONFIRMED_STATUSES.includes(st) && opts.preserveActualWork &&'));
      expect(commit, contains('srvActualWorkReasonOf(w.data()) != null'));
      expect(commit.indexOf('outcome: "preserved"'), greaterThan(0));
      expect(commit.indexOf('outcome: "preserved"'), lessThan(commit.indexOf('tx.update(')),
          reason: '보존 판정이 첫 쓰기보다 앞이어야 한다');
    });

    test('14 다섯 호출부가 같은 helper를 쓴다', () {
      // [ARCHIVE-CASCADE-PAGINATION] 비활성화의 세 호출(공고별·잔여 계약 대기·잔여 확정)이
      //   사업장 전체 페이지 루프 하나(srvRunBusinessArchiveCascade)로 합쳐졌다.
      // [판정294 F294-DEL-01] 공고 삭제는 같은 경계를 srvPostingCleanupCommit(실근무 판정 · 같은 거래)으로 지킨다(13).
      expect('srvLifecycleCancelBulk('.allMatches(cf).length, 4,
          reason: '정의 1 + 탈퇴 1 + 비활성화 1 + 사업장삭제 1');
      expect('srvPostingCleanupAll('.allMatches(cf).length, 3,
          reason: '정의 1 + 공고삭제 1 + 슬롯삭제 1');
      expect('srvLifecycleCancelOne('.allMatches(cf).length, 2,
          reason: '정의 1 + bulk 내부 1');
    });
  });

  group('INV-4 — 보존한 건은 좌석·근태도 그대로 (§14·§16)', () {
    test('15 탈퇴: 카운터 집계가 취소된 건에서만 나온다', () {
      final f = _flat(_codeOf(_sliceOf(cfRaw,
          'const allAppDocs = [...pendingSnap.docs, ...delReport.canceled];',
          '// [BUG-C027 FIX]')));
      expect(f, contains('for (const doc of allAppDocs)'));
      expect(f, contains('confirmedApps.push('));
    });

    test('16 탈퇴: 보존 건의 근태를 absent로 만들지 않는다', () {
      expect(cf, contains('if (appId && delPreservedIds.has(appId)) continue;'));
    });

    test('17 사업장 삭제: attendance 대상이 취소한 건으로 좁혀졌다', () {
      expect(cf, contains('const appIds = bizDelReport.canceled.map((d) => d.id);'));
      expect(cf, isNot(contains('const appIds = appsSnap.docs.map((d) => d.id);')));
    });

    test('18 공고 삭제: 보존 건은 알림·grant 회수도 하지 않는다', () {
      // [판정294 F294-DEL-01] 보존은 거래 안에서 쓰기 0 으로 끝난다(열람권 회수·계약 무효보다 앞에서 return).
      final commit = _flat(_codeOf(_sliceOf(cfRaw, 'async function srvPostingCleanupCommit(', 'async function srvPostingCleanupAll(')));
      final keep = commit.indexOf('return {...base, outcome: "preserved" as const, data: fd};');
      expect(keep, greaterThan(0));
      expect(keep, lessThan(commit.indexOf('tx.update(gs.ref, {status: "revoked"')));
      expect(keep, lessThan(commit.indexOf('tx.update(cs.ref, {status: "voided"')));
      // 알림 대상은 실제 취소한 건뿐 — 보존은 삭제 재확인에서 빼는 집합에만 들어간다.
      final del = _flat(_codeOf(_sliceOf(cfRaw, 'export const callableDeleteTO =', 'export const callableCloseSlots =')));
      expect(del, contains('if (o.outcome === "preserved") preservedAppIds.add(o.id);'));
      expect(del, contains('if (o.outcome === "canceled" && o.data && typeof o.data.uid === "string") {'));
    });

    test('19 보존 건수를 응답과 로그에 남긴다', () {
      expect(cf, contains('preservedCount: delPreserved.length'));
      expect(cf, contains('[lifecycle] 실근무 보존'));
      // [ARCHIVE-CASCADE-PAGINATION] 비활성화는 보존(실근무 계약 대기)을 사업장 문서에 남긴다.
      expect(cf, contains('else if (cls === "WORKED_CONTRACT_PENDING") c.preservedWorkedContractPending++;'));
      expect(cf, contains('archiveCascade: {state: r.state, counts: r.counts,'));
    });
  });

  group('INV-5 — 모르면 보존한다 (§7)', () {
    test('20 트랜잭션 실패는 보존으로 센다', () {
      expect(bulk, contains('} catch (e) {'));
      expect(bulk, contains('return "preserved" as SrvLifecycleCancelOutcome;'));
    });

    test('21 실패를 "취소함"으로 바꾸는 분기가 없다', () {
      expect(bulk, isNot(contains('return "canceled" as')));
      expect(bulk, isNot(contains('catch (e) { canceled.push')));
    });

    test('22 실패한 트랜잭션은 아무것도 쓰지 않는다', () {
      // tx.update는 커밋 성공 시에만 반영된다 — 부분 쓰기 경로가 없다.
      expect(one, isNot(contains('await doc.ref.update(')));
      expect(one, isNot(contains('batch.commit()')));
    });
  });

  group('INV-6 — NO_SHOW는 실근무가 아니다 (§6)', () {
    test('23 좌석 회수 경로가 막히지 않았다', () {
      expect(cf, contains('const releaseWorkRefs = await srvActualWorkAttendanceRefs('));
      final r = _codeOf(_sliceOf(cfRaw,
          'function srvActualWorkReasonOf(', '\n}'));
      expect(r, contains('if (ATTENDANCE_NON_WORK_STATUSES.includes(st)) return null;'));
    });

    test('24 NO_SHOW의 wageStatus=confirmed에 속지 않는다', () {
      final r = _codeOf(_sliceOf(cfRaw,
          'function srvActualWorkReasonOf(', '\n}'));
      expect(r.indexOf('ATTENDANCE_NON_WORK_STATUSES'),
          lessThan(r.indexOf('WAGE_SETTLEMENT_STARTED_STATUSES')));
    });
  });

  group('INV-7 — 미래 확정 취소는 계속 가능 (§8)', () {
    test('25 한 건 보존이 전체를 세우지 않는다', () {
      expect(bulk, contains('canceled.push(d)'));
      expect(bulk, contains('preserved.push('));
      // 보존 발생 시 throw하지 않는다.
      expect(bulk, isNot(contains('throw new HttpsError')));
    });

    test('26 PENDING은 판정 대상이 아니다', () {
      final f = _flat(_codeOf(_sliceOf(cfRaw,
          'export const callableDeleteAccountApplications', 'return {')));
      expect(f, contains('[...contractSnap.docs, ...confirmedSnap.docs],'));
      expect(f, isNot(contains('[...pendingSnap.docs, ...contractSnap.docs, ...confirmedSnap.docs]')));
    });

    test('27 단건 취소 경로는 차단(throw)을 유지한다', () {
      expect(cf, contains('srvAssertNoActualWorkInTx(tx, cancelWorkRefs, ACTUAL_WORK_BLOCK_MESSAGE)'));
      expect(cf, contains('const ACTUAL_WORK_BLOCK_MESSAGE ='));
    });

    test('28 퇴사·해지 경로를 건드리지 않았다', () {
      // [.5-PATCH] 두 종료가 하나의 효력 전환을 공유하게 되면서
      //   cancelReason 이 exitKind 로 분기한다. 이 테스트의 관심사는
      //   lifecycle bulk-cancel 이 종료 경로로 새지 않는 것이다 — 그대로다.
      expect(cf, contains(r'cancelReason: `${exitKind}_EFFECTIVE`'));
      expect(cf, contains('exitQuery("terminationStatus", "APPROVED"'));
      final resign = _flat(_codeOf(_sliceOf(cfRaw,
          r'cancelReason: `${exitKind}_EFFECTIVE`', 'contractFreshSnaps')));
      expect(resign, isNot(contains('srvLifecycleCancelBulk')));
    });
  });

  group('범위 — 만들지 않은 것 (§21)', () {
    test('29 새 status·새 컬렉션을 만들지 않았다', () {
      for (final banned in [
        'ARCHIVED', 'LIFECYCLE_CANCELED', 'WORK_PRESERVED',
        'archivedApplications',
      ]) {
        expect(cf, isNot(contains(banned)), reason: banned);
      }
    });

    test('30 급여를 0으로 만드는 lifecycle 경로가 없다', () {
      for (final w in [
        'finalWage: 0, cancelReason',
        'wageStatus: "pending", cancelReason',
      ]) {
        expect(_flat(cf), isNot(contains(w)), reason: w);
      }
    });
  });
}
