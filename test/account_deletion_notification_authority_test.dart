// [R7-P4.4E.11C.0C.0a.5] 탈퇴한 사람에게 알림이 계속 생겼다
//
// 가장 분명한 경로는 급여였다. 근로자는 미이체 급여를 남긴 채 탈퇴할 수 있고
// (탈퇴 blocker 에서 warning 이지 hardBlock 이 아니다), 보존된 근태에 대해
// 나중에 관리자가 급여를 확정하면 `srvNotifyWageEvent` 가 돈다. 그때는 user
// 문서도 Auth 도 없다 — 그래서 `accountStatus` 로는 막을 수 없었고, 만들어진
// 알림을 지울 주인도 없었다.
//
// Final 에서 한 번 더 지우는 것은 해결책이 아니다. 지운 뒤에 오는 사건이
// 문제이기 때문이다. **writer authority** 를 막아야 한다.
//
// 그런데 persistent notification writer 는 약 68곳이었다. 그래서 emitter 마다
// `if (user exists)` 를 심지 않고, persistence 자체에 canonical authority 를
// 하나 두었다.
//
//   srvPersistNotification / srvPersistNotificationWithId
//     → 같은 transaction 에서 tombstone 을 읽고 create 한다
//
// 이미 domain transaction 안에서 알림을 쓰는 세 자리는 그 결합을 풀지 않고
// **같은 transaction** 에서 `srvDeletionBarrierExistsInTx` 를 읽는다.
//
// 고정하는 것
//   NOTIF-AUTH-*   canonical helper 계약
//   NOTIF-TX-*     원자성 (읽기-쓰기 같은 transaction)
//   NOTIF-WAGE-*   확정된 BLOCKER 경로
//   NOTIF-FAN-*    fanout 은 수신자별 독립
//   NOTIF-EMIT-*   emitter family 대표
//   NOTIF-BYPASS-* raw writer 가 남지 않았다 (미래 회귀 탐지)
//   NOTIF-TRIG-*   onNotificationCreated 가 삭제된 문서를 되살리지 않는다
//   NOTIF-REG-*    기존 계약 회귀
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'support/server_source.dart';

String _src(String p) {
  final f = File(p);
  if (!f.existsSync()) throw StateError('소스를 찾지 못했다: $p');
  return readRepoSource(p);
}

String _codeOf(String src) => src
    .split(RegExp(r'\r?\n'))
    .where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('*') && !t.startsWith('/*');
    })
    .join('\n');

String _flat(String s) => s.replaceAll(RegExp(r'\s+'), ' ');

int _at(String s, String needle) {
  final i = s.indexOf(needle);
  if (i < 0) throw StateError('경계를 찾지 못함: $needle');
  return i;
}

String _between(String s, String from, String to) {
  final a = _at(s, from);
  final b = s.indexOf(to, a);
  if (b < 0) throw StateError('끝 경계를 찾지 못함: $to');
  return s.substring(a, b);
}

int _count(String s, String needle) {
  var n = 0;
  var i = 0;
  while (true) {
    final k = s.indexOf(needle, i);
    if (k < 0) return n;
    n++;
    i = k + needle.length;
  }
}

String _fn(String raw, String name) {
  final a = raw.indexOf('export const $name');
  if (a < 0) throw StateError('$name 을 찾지 못함');
  final rel = raw.substring(a).indexOf('\n);');
  if (rel < 0) throw StateError('$name 의 끝을 찾지 못함');
  return _codeOf(raw.substring(a, a + rel));
}

String _helper(String raw, String name) {
  final a = raw.indexOf('function $name(');
  if (a < 0) throw StateError('$name 을 찾지 못함');
  final rel = raw.substring(a).indexOf('\n}');
  if (rel < 0) throw StateError('$name 의 끝을 찾지 못함');
  return _codeOf(raw.substring(a, a + rel));
}

/// 앵커를 **포함하는** transaction 블록.
String _txBlock(String src, String anchor) {
  final a = _at(src, anchor);
  final t = src.lastIndexOf('runTransaction(async (tx) => {', a);
  if (t < 0) throw StateError('앵커를 감싸는 transaction 이 없다: $anchor');
  final end = src.indexOf('});', a);
  return src.substring(t, end < 0 ? src.length : end);
}

/// `users/{uid}/notifications` 에 **직접** 쓰는 자리를 찾아 enclosing 함수명과
/// 함께 돌려준다.
///
///   문자열 개수만 세지 않는다(§87). 각 callsite 의 enclosing 함수를 분류해서
///   "허용된 자리"가 아닌 곳이 생기면 잡는다.
List<_RawSite> _rawNotificationWrites(String raw) {
  final lines = raw.split(RegExp(r'\r?\n'));
  final out = <_RawSite>[];
  for (var i = 0; i < lines.length; i++) {
    // [N2 · D296-FCM-01] 알림 문서 ref 는 `collection("notifications")` 체인 말고도
    //   경로 문자열(`users/${…}/notifications/${…}` — 예: trigger 의 srvEventDocRef 대체 경로 · db.doc)로도 만들 수 있다.
    //   그 꼴도 같은 raw writer 후보로 센다(감시 범위를 좁히지 않는다). 경로 문자열 자체가 문서 ref 이므로 창 검사 없이 자리로 둔다.
    final tmpl = lines[i].contains('/notifications/\${');
    if (!lines[i].contains('collection("notifications")') && !tmpl) continue;
    final win = lines
        .sublist(i, i + 8 > lines.length ? lines.length : i + 8)
        .join(' ')
        .replaceAll(RegExp(r'\s+'), ' ');
    // 읽기 전용 chain 은 제외
    final head = win.length > 140 ? win.substring(0, 140) : win;
    if (!tmpl && RegExp(r'\.where\(|\.orderBy\(|\.limit\(\d').hasMatch(head)) continue;
    if (!tmpl && !RegExp(r'\.add\(|\.create\(|\.set\(|\.doc\(').hasMatch(win)) continue;
    var fn = '?';
    for (var k = i; k >= 0; k--) {
      final m = RegExp(r'^(?:export const (\w+)|async function (\w+)|function (\w+))')
          .firstMatch(lines[k]);
      if (m != null) {
        fn = m.group(1) ?? m.group(2) ?? m.group(3) ?? '?';
        break;
      }
    }
    out.add(_RawSite(i + 1, fn, win));
  }
  return out;
}

class _RawSite {
  _RawSite(this.line, this.fn, this.window);
  final int line;
  final String fn;
  final String window;
}

void main() {
  final raw = _src('functions/src/index.ts');
  final code = _codeOf(raw);

  group('NOTIF-AUTH — canonical helper 계약', () {
    test('NOTIF-AUTH-01 helper 가 tombstone 을 유일한 근거로 본다 (§2·§3·§4)', () {
      final h = _helper(raw, 'srvPersistNotificationWithId');
      expect(h, contains('srvDeletionBarrierExistsInTx(tx, recipientUid)'));
      // accountStatus·user 문서 존재·role·fcmToken 은 근거가 아니다.
      for (final bad in [
        'accountStatus',
        'userSnap',
        '.exists',
        'fcmToken',
        'role',
      ]) {
        expect(h, isNot(contains(bad)), reason: '$bad 을 근거로 쓰면 안 된다');
      }
    });

    test('NOTIF-AUTH-02 suppression 은 오류가 아니다 (§21·§28)', () {
      final h = _helper(raw, 'srvPersistNotificationWithId');
      expect(_flat(h), contains('suppressed: !created'));
      expect(h, isNot(contains('throw new HttpsError')));
    });

    test('NOTIF-AUTH-03 random id 의미를 보존한다 (§14)', () {
      final h = _helper(raw, 'srvPersistNotificationWithId');
      expect(_flat(h), contains('notificationId ? col.doc(notificationId) : col.doc()'));
      final thin = _helper(raw, 'srvPersistNotification');
      expect(_flat(thin),
          contains('srvPersistNotificationWithId(recipientUid, null, payload)'));
    });

    test('NOTIF-AUTH-04 결정적 id 의 중복 방지 의미를 보존한다 (§15·§16·§55)', () {
      // `create` 는 문서가 이미 있으면 ALREADY_EXISTS(code 6)로 실패한다.
      // set/merge 로 바꾸면 기존 dedupe 계약이 깨진다.
      final h = _helper(raw, 'srvPersistNotificationWithId');
      expect(h, contains('tx.create(ref, payload)'));
      expect(h, isNot(contains('tx.set(')));
      expect(h, isNot(contains('merge')));
    });

    test('NOTIF-AUTH-05 수신자를 특정할 수 없으면 쓰지 않는다', () {
      final h = _flat(_helper(raw, 'srvPersistNotificationWithId'));
      expect(h, contains('recipientUid.includes("/")'));
      expect(h, contains('return {created: false, suppressed: true, notificationId: null};'));
    });
  });

  group('NOTIF-TX — 원자성 (§17·§18·§19)', () {
    test('NOTIF-TX-01 barrier read 와 create 가 같은 transaction 이다', () {
      final h = _helper(raw, 'srvPersistNotificationWithId');
      final tx = _txBlock(h, 'srvDeletionBarrierExistsInTx');
      expect(tx, contains('srvDeletionBarrierExistsInTx(tx, recipientUid)'));
      expect(tx, contains('tx.create(ref, payload)'));
      expect(_at(tx, 'srvDeletionBarrierExistsInTx'),
          lessThan(_at(tx, 'tx.create(ref, payload)')));
    });

    test('NOTIF-TX-02 transaction 밖 precheck 를 authority 로 쓰지 않는다', () {
      // [R7-P4.4E.11C.0C 갱신] 상수 선언 + ensure helper + in-tx helper +
      //   삭제 재개 상태 질의(읽기 전용) = 4. 알림 생성 경로는 여전히
      //   in-tx helper 하나만 쓴다.
      // [R7-P4.4E.11C.0C.1 갱신] + Final 의 Auth-tail 증거 읽기 = 5.
      // [ALFIT-AUTH-KAKAO-ONBOARDING.1 갱신] 6 → 7. + 옛 가입중단의 tombstone 존재 **읽기**(거부용). 알림 경로와 무관.
      // [판정281 서버 확정 갱신 2026-11-26] 7 → 8. + 공통 onCall 진입 판정의 caller tombstone **읽기**(거부 전용 · 알림 경로와 무관).
      expect(_count(code, 'ACCOUNT_DELETION_TOMBSTONE_COL'), 8);
      expect(_helper(raw, 'srvAssertCallerNotInDeletion'), isNot(contains('srvPersistNotification')));
      expect(_fn(raw, 'callableGetAccountDeletionRecoveryState'),
          isNot(contains('srvPersistNotification')));
      final h = _helper(raw, 'srvDeletionBarrierExistsInTx');
      expect(h, contains('await tx.get('));
      expect(h, isNot(contains('catch')));
    });

    test('NOTIF-TX-03 barrier 읽기 실패를 "수신 가능"으로 바꾸지 않는다 (§20)', () {
      final h = _flat(_helper(raw, 'srvDeletionBarrierExistsInTx'));
      // 형식 이상 → fail-closed(true). 읽기 실패는 throw 되어 호출부로 간다.
      expect(h, contains('return true;'));
      expect(h.indexOf('return true;'), lessThan(h.indexOf('await tx.get(')));
    });
  });

  group('NOTIF-WAGE — 확정된 BLOCKER 경로 (§10·§41·§42)', () {
    test('NOTIF-WAGE-01 srvNotifyWageEvent 가 canonical helper 를 거친다', () {
      final h = _helper(raw, 'srvNotifyWageEvent');
      expect(h, contains('srvPersistNotificationWithId(r.userId,'));
      // 직접 쓰기가 남아 있지 않다.
      expect(h, isNot(contains('collection("notifications")')));
    });

    test('NOTIF-WAGE-02 결정적 id 와 code 6 처리가 그대로다', () {
      final h = _helper(raw, 'srvNotifyWageEvent');
      expect(_flat(h),
          contains(r'`${idPrefix}_${r.attendanceId}_${r.userId}`'));
      expect(_flat(h), contains(r'if ((r.reason as {code?: number})?.code === 6) return;'));
    });

    test('NOTIF-WAGE-03 급여 truth 는 바뀌지 않았다 (§43)', () {
      // 알림 억제가 근태·이체 상태를 건드리지 않는다.
      final h = _helper(raw, 'srvNotifyWageEvent');
      for (final bad in ['wageStatus', 'finalWage', 'transferredAt']) {
        expect(h, isNot(contains(bad)));
      }
    });
  });

  group('NOTIF-FAN — fanout 은 수신자별 독립 (§33·§34·§59)', () {
    test('NOTIF-FAN-01 createNotification fanout 이 helper 를 거친다', () {
      final f = _fn(raw, 'createNotification');
      expect(_flat(f), contains('newRecipients.map((subAdminUid) => srvPersistNotification('));
      // batch 직접 쓰기가 사라졌다.
      expect(f, isNot(contains('batch.set(ref,')));
    });

    test('NOTIF-FAN-02 한 수신자 억제가 전체를 실패시키지 않는다', () {
      final f = _fn(raw, 'createNotification');
      expect(f, contains('Promise.allSettled'));
      expect(_flat(f), contains('suppressed=\${fanoutSuppressed}'));
    });

    test('NOTIF-FAN-03 primary recipient 도 같은 authority 를 거친다 (§32)', () {
      final f = _fn(raw, 'createNotification');
      expect(f, contains('await srvPersistNotification(userId, payload)'));
    });

    test('NOTIF-FAN-04 관리자 다중 수신 transaction 이 수신자별로 판정한다', () {
      // D-15 계약 만료 알림 — marker 결합을 유지한 채 같은 TX 에서 수신자별
      // barrier 를 읽는다. 모든 읽기가 쓰기보다 앞이어야 하므로 루프 밖에서
      // 한 번에 읽는다.
      final sched = _between(
          code, 'async function processContractRenewalChecks', 'export const');
      expect(_flat(sched), contains(
          'adminIds.map((adminId) => srvDeletionBarrierExistsInTx(tx, adminId))'));
      expect(_flat(sched), contains('if (adminBlocked[i]) continue;'));
    });

    test('NOTIF-FAN-05 SubAdmin 권한 정책은 바뀌지 않았다 (§60·§61)', () {
      final f = _fn(raw, 'createNotification');
      expect(f, contains('getSubAdminsWithPermission(fanoutBizId, requiredPerm)'));
      expect(f, contains('!bizAdminIds.includes(id)'));
    });
  });

  group('NOTIF-EMIT — emitter family 대표 (§40·§78)', () {
    test('NOTIF-EMIT-01 대표 emitter 들이 canonical helper 를 거친다', () {
      // application · contract · schedule · termination/resignation ·
      // review · scheduler · ID-card/member 각 하나씩.
      final reps = <String, String>{
        'callableApplyToTO': 'srvPersistNotification(',
        'callableFinalizeEmployerSignature': 'srvPersistNotification',
        'callableApproveScheduleChangeRequest': 'srvPersistNotification(',
        'callableApproveTermination': 'srvPersistNotification(',
        'callableApproveResignation': 'srvPersistNotification(',
        'callableRespondIdCardAccessRequest': 'srvPersistNotification(',
        'callableAcceptInvitation': 'srvPersistNotification(',
        'callableInviteWorker': 'srvPersistNotification',
      };
      // [L56 r3 · L57 r5] 알림 쓰기는 둘 중 하나로 canonical helper 를 거친다.
      //   ① 본문에서 직접 `srvPersistNotification(` · ② 같은 트랜잭션 안에서 `direct` 알림 작업을
      //   만들고(`tx.create(…, srvNotificationJobDoc("direct", …)`), 작업 실행기가
      //   `srvPersistNotificationWithId(` 로 쓴다(응답 뒤 fire-and-forget 유실 제거 · 판정291 L56).
      //   지키려던 것은 "raw writer 가 아니라 정본 helper 를 거친다" 이므로 경로만 넓힌다.
      // [판정292 시험 핀] '둘 중 하나' 는 **정확히 하나**다 — 둘 다 없으면(누락) 실패, 둘 다 있으면(같은 사건 이중 발송 가능) 실패.
      //   job 경로는 실행기 결속까지 본다: direct 분기가 작업의 수신자·결정적 id 로 canonical helper 를 부르고
      //   이미 있는 알림(ALREADY_EXISTS=6)은 skip 한다.
      final runner = _helper(raw, 'srvRunNotificationJob');
      final runnerDirect = runner.contains('job.kind === "direct"') &&
          runner.contains('const recipientUid = job.recipientUid as string;') &&
          runner.contains('srvPersistNotificationWithId(recipientUid, job.notificationId as string,') &&
          runner.contains('?.code !== 6');
      expect(runnerDirect, isTrue, reason: '작업 실행기의 direct 분기가 canonical helper 와 결속되지 않았다');
      // [L56 r5] 거래 변수 이름은 함수마다 다르다(tx · invTx …) — 작업을 만든 그 거래가 앞에서 열렸는지 본다.
      final txJob = RegExp(r'\b(\w*[tT]x)\.create\(\w+, srvNotificationJobDoc\("direct", \{');
      reps.forEach((fnName, needle) {
        final body = _fn(raw, fnName);
        final m = txJob.firstMatch(body);
        final viaJob = m != null && (() {
          final open = body.indexOf('runTransaction(async (${m.group(1)}) => {');
          final rec = body.indexOf('recipientUid:', m.end);
          return open >= 0 && open < m.start && rec > m.end && rec - m.end < 400;
        })();
        final direct = body.contains(needle);
        expect(direct || viaJob, isTrue,
            reason: '$fnName 이 canonical helper 를 거치지 않는다(직접 호출도 같은 거래 작업도 없다)');
        expect(direct && viaJob, isFalse,
            reason: '$fnName 에 직접 호출과 같은 거래 작업이 함께 있다 — 같은 사건 이중 발송 가능');
      });
    });

    test('NOTIF-EMIT-02 scheduler 계열도 helper 를 거친다', () {
      final rev = _helper(raw, '_sendReviewRequestNotification');
      expect(rev, contains('srvPersistNotification('));
      final match = _between(
          code, 'async function _dispatchToMatchNotifications', '\n}');
      expect(match, contains('srvPersistNotificationWithId(uid,'));
    });

    test('NOTIF-EMIT-03 payload field 가 유실되지 않았다 (§79)', () {
      // prefix 만 치환했으므로 payload literal 은 그대로여야 한다.
      final h = _helper(raw, 'srvNotifyWageEvent');
      // `body` 는 위에서 계산해 shorthand(`body,`)로 넘긴다 — `body:` 가 아니다.
      for (final k in ['userId:', 'type:', 'title:', 'body,', 'data:',
        'category:', 'isRead:', 'createdAt:']) {
        expect(h, contains(k), reason: '$k 가 사라졌다');
      }
    });
  });

  group('NOTIF-BYPASS — raw writer 가 남지 않았다 (§84·§86·§87)', () {
    test('NOTIF-BYPASS-01 직접 쓰는 자리는 허용 목록뿐이다', () {
      final sites = _rawNotificationWrites(raw);
      final fns = sites.map((s) => s.fn).toSet();
      // 허용: canonical helper 둘(자기 transaction 버전 · 호출자 transaction
      // 버전) · FCM 플래그 update · 같은 transaction 안에서 barrier 를 읽는
      // 세 자리.
      //
      // [R7-APPLICATION-LIFECYCLE.1E] `srvPersistNotificationInTx` 가 늘었다.
      //   이미 transaction 안에 있는 writer(좌석 계약의 쓰기 단계)는
      //   `srvPersistNotificationWithId` 를 쓸 수 없다 — 그것이 자기
      //   transaction 을 열기 때문이다. 그 자리에서 컬렉션을 직접 쓰면 writer
      //   가 다시 흩어지므로, 같은 의미의 동기 버전을 canonical 로 둔다.
      //   barrier 는 호출자가 **읽기 구간에서** 읽는다(BYPASS-02b).
      expect(fns, {
        'srvPersistNotificationWithId',
        'srvPersistNotificationInTx',
        'onNotificationCreated',
        'sendWorkReminders',
        'processContractRenewalChecks',
      }, reason: '새 raw notification writer 가 생겼다: ${sites.map((s) => "${s.fn}@${s.line}").toList()}');
    });

    test('NOTIF-BYPASS-02 허용된 in-TX 자리는 같은 TX 에서 barrier 를 읽는다', () {
      // sendWorkReminders
      final wr = _between(code, 'async function sendWorkReminders', '\n}');
      final wrTx = _txBlock(wr, 'srvDeletionBarrierExistsInTx(tx, userId)');
      expect(wrTx, contains('tx.set(notifRef,'));
      expect(_at(wrTx, 'srvDeletionBarrierExistsInTx'),
          lessThan(_at(wrTx, 'tx.set(notifRef,')));

      // processContractRenewalChecks — 두 자리 모두
      final pc = _between(
          code, 'async function processContractRenewalChecks', 'export const');
      // [RETRY-OVERLAP 2026-10-27] D+3 퇴사·계약해지 자동 승인이 근로자·관리자 알림을
      //   승인과 같은 transaction 에 쓴다(in-TX helper) — 그 둘이 각각 근로자 1 + 관리자 1
      //   barrier 를 읽는다. 2(D-15·D-0) + 4 = 6.
      expect(_count(pc, 'srvDeletionBarrierExistsInTx(tx,'), 6);
      expect(pc, isNot(contains('await notifRef.create(')));
      // 부정 대조: 승인 뒤 transaction 밖에서 보내던 비동기 발송이 남아 있지 않다.
      expect(pc, isNot(contains('[D+3 퇴사] 근무자 알림 실패')));
      expect(pc, isNot(contains('[D+3 계약해지] 관리자 알림 실패')));
    });

    test('NOTIF-BYPASS-02b in-TX helper 의 호출자가 barrier 를 읽는다', () {
      // helper 자신은 읽을 수 없다 — transaction 은 쓰기 뒤의 읽기를 막는다.
      final h = _between(code, 'function srvPersistNotificationInTx(', '\n}');
      expect(h, isNot(contains('srvDeletionBarrierExistsInTx')));
      expect(h, isNot(contains('tx.get(')));
      expect(h, contains('tx.set('));
      expect(h, isNot(contains('tx.create(')));

      // 그래서 호출자가 읽기 구간에서 읽는다. 현재 호출자는 좌석 계약 하나다.
      final callers = RegExp(r'srvPersistNotificationInTx\(')
          .allMatches(code)
          .length;
      // [SIM-RECONFIRM-NOTIF-CONTRACT] 호출자 +1: 리컨펌 H-1 관리자 경고.
      // [RETRY-OVERLAP 2026-10-27] 호출자 +7: 스케줄러 사건 알림을 업무 전이와 같은
      //   transaction 에 쓴다 — 마감 자동취소 helper 1 · 장기 게시 만료 1 · 리컨펌 H-2 1 ·
      //   D+3 퇴사(근로자·관리자) 2 · D+3 계약해지(근로자·관리자) 2 ·
      //   자정 퇴사 경고(D+1·D+2) 공용 claim helper 1.
      // [SERVER-MERGE-1 §6차 2026-11-26] 호출자 +1: 노쇼 원장 보류 경보(srvNsDeliverPendingAlert) —
      //   같은 transaction 읽기 구간에서 srvDeletionBarrierExistsInTx 를 읽은 뒤 helper 를 부른다(아래 루프가 증명).
      expect(callers, 12, reason: '정의 1 + 호출 11 — 새 호출자는 barrier 를 증명해야 한다');
      // 모든 호출자: 감싸는 transaction 안에서 helper 호출 **앞**에 barrier 를 읽는다.
      //   예외는 좌석 계약 쓰기 단계 하나 — barrier 를 읽기 단계 함수에서 읽어 plan 으로 넘긴다(아래).
      final fnHead = RegExp(r'\n(?:async function|function|export const) ');
      var k = 0;
      var checked = 0;
      while (true) {
        k = code.indexOf('srvPersistNotificationInTx(', k + 1);
        if (k < 0) break;
        if (code.substring(k - 9, k) == 'function ') continue; // 정의
        final fnStart = code.lastIndexOf(fnHead, k);
        final fnName = code.substring(fnStart + 1, code.indexOf('(', fnStart + 1));
        if (fnName.contains('srvApplySeatCommitOverlap')) continue;
        final t = code.lastIndexOf('runTransaction(async (tx) => {', k);
        expect(t, greaterThan(fnStart), reason: '$fnName — helper 호출이 transaction 밖이다');
        final seg = code.substring(t, k);
        expect(seg, contains('srvDeletionBarrierExistsInTx('),
            reason: '$fnName — 같은 transaction 에서 barrier 를 helper 앞에 읽지 않았다');
        checked++;
      }
      expect(checked, 10, reason: 'H-1 1 + 스케줄러 사건 8 + 노쇼 원장 보류 경보 1(§6차)');

      // 리컨펌 H-1 — 같은 transaction 의 읽기 구간에서 barrier 를 읽고, 막힌 수신자는
      //   건너뛴 뒤에만 helper 를 부른다. 발송 표식도 같은 transaction 에서 쓴다.
      final rc = _between(code, 'async function sendReconfirmNotifications(',
          '\n}');
      final rcTx = _txBlock(rc, 'srvDeletionBarrierExistsInTx(tx, u)');
      expect(rcTx, contains('srvDeletionBarrierExistsInTx(tx, u)'));
      expect(rcTx, contains('if (blocked[i]) return;'));
      expect(_at(rcTx, 'srvDeletionBarrierExistsInTx(tx, u)'),
          lessThan(_at(rcTx, 'srvPersistNotificationInTx(')));
      // [RETRY-OVERLAP 2026-10-27] 표식은 **그 회차**(reconfirmSentAt) 이후일 때만 '이미 경고함'이다.
      expect(rcTx, contains('f.reconfirmAdminWarnedAt instanceof Timestamp'));
      expect(rcTx, contains('warnedAt.toMillis() >= sentAt.toMillis()'));
      // 발송 표식은 그 transaction 의 쓰기 구간(helper 호출 뒤, transaction 반환 전)에 있다.
      final txStart = rc.lastIndexOf(
          'runTransaction(async (tx) => {', _at(rc, 'srvDeletionBarrierExistsInTx(tx, u)'));
      final h1Call = rc.indexOf('srvPersistNotificationInTx(', txStart);
      final mark = _at(rc, 'tx.update(doc.ref, {reconfirmAdminWarnedAt: serverNow});');
      expect(mark, greaterThan(h1Call));
      expect(mark, lessThan(rc.indexOf('if (warned) h1Count++;', txStart)));

      final collect = _between(
          code, 'async function srvCollectSeatCommitOverlap(',
          'function srvApplySeatCommitOverlap(');
      expect(collect,
          contains('srvDeletionBarrierExistsInTx(tx, applicantUid)'));
      final apply = _between(
          code, 'function srvApplySeatCommitOverlap(',
          'export const callableReportLate');
      expect(apply, contains('!plan.notifySuppressed'));
      expect(_at(apply, '!plan.notifySuppressed'),
          lessThan(_at(apply, 'srvPersistNotificationInTx(')));
    });

    test('NOTIF-BYPASS-03 onNotificationCreated 는 create 가 아니다', () {
      final f = _fn(raw, 'onNotificationCreated');
      expect(f, contains('notifRef.update('));
      expect(f, isNot(contains('notifRef.create(')));
      expect(f, isNot(contains('notifRef.set(')));
    });

    test('NOTIF-BYPASS-04 batch 직접 쓰기가 사라졌다', () {
      for (final bad in [
        'cancelBatch.set(',
        'contractBatch.set(notifRef',
        'reminderBatch.set(notifRef',
      ]) {
        expect(code, isNot(contains(bad)), reason: '$bad 가 남아 있다');
      }
    });
  });

  group('NOTIF-TRIG — trigger 가 삭제된 문서를 되살리지 않는다 (§45·§46)', () {
    test('NOTIF-TRIG-01 fcmSent 기록은 update 뿐이다', () {
      final f = _fn(raw, 'onNotificationCreated');
      expect(_flat(f), contains('await notifRef.update({ fcmSent: true,'));
      // set merge 로 바꾸면 삭제된 문서가 되살아난다.
      expect(f, isNot(contains('{merge: true}')));
    });

    test('NOTIF-TRIG-02 문서가 없으면 발송하지 않는다', () {
      // [N2 · D296-FCM-01] 점유 결과가 true/false 에서 MISSING|SENT|BUSY|CLAIMED 로 나뉘었다(삭제·이미 발송·발송 중 구분).
      //   지키려던 것은 그대로다 — 문서가 없으면 점유 쓰기 없이 끝나고, 발송(sendEachForMulticast) 전에 return 한다.
      final f = _flat(_fn(raw, 'onNotificationCreated'));
      expect(f, contains('if (!doc.exists) return "MISSING";'));
      final missing = f.indexOf('return "MISSING";');
      final claimWrite = f.indexOf('tx.update(notifRef');
      expect(missing >= 0 && claimWrite > missing, isTrue,
          reason: '문서가 없을 때 점유 쓰기 전에 끝나야 한다(삭제된 문서 되살리기 0)');
      final branch = f.indexOf('if (fcmClaim === "MISSING") {');
      final nextBranch = f.indexOf('if (fcmClaim === "SENT")');
      final send = f.indexOf('sendEachForMulticast(');
      expect(branch >= 0 && nextBranch > branch && send > nextBranch, isTrue,
          reason: 'MISSING 분기는 발송보다 앞에 있어야 한다');
      expect(f.substring(branch, nextBranch), contains('return; }'),
          reason: 'MISSING 이면 발송 없이 끝난다');
    });

    test('NOTIF-TRIG-03 [N2] 경로 문자열로 만든 알림 ref 도 raw writer 감시 대상이다(음성)', () {
      // 감시기가 경로 문자열 꼴을 놓치면 NOTIF-BYPASS-01 이 새 raw writer 를 못 본다.
      const fake = 'export const evilWriter = onCall(async () => {\n'
          '  const r = db.doc(`users/\${uid}/notifications/\${id}`);\n'
          '  await r.set({title: "x"});\n'
          '});\n';
      expect(_rawNotificationWrites(fake).map((s) => s.fn).toSet(), {'evilWriter'});
      // trigger 는 이벤트 본문 ref 를 쓰고, params 경로는 대체용으로만 넘긴다.
      final f = _flat(_fn(raw, 'onNotificationCreated'));
      expect(f, contains('const notifRef = srvEventDocRef([snapshot],'));
      final h = _flat(_helper(raw, 'srvEventDocRef'));
      for (final bad in ['.set(', '.create(', '.add(', '.update(']) {
        expect(h, isNot(contains(bad)), reason: 'srvEventDocRef 는 ref 만 고른다(쓰기 0)');
      }
    });
  });

  group('NOTIF-REG — 기존 계약 회귀', () {
    test('NOTIF-REG-01 createNotification 반환 스키마가 유지된다 (§30)', () {
      final f = _fn(raw, 'createNotification');
      expect(f, contains('return {id: persisted.notificationId};'));
      // 새 상태값을 노출하지 않는다(§29).
      for (final bad in ['ACCOUNT_DELETED', 'DELETING_USER', 'TOMBSTONED']) {
        expect(f, isNot(contains(bad)));
      }
    });

    test('NOTIF-REG-02 Final 의 notification cleanup 이 그대로다 (§64·§65·§66)', () {
      final cleanup = _helper(raw, 'srvCleanupDeletionOwnedPersonal');
      expect(cleanup, contains('collection("notifications")'));
      expect(_flat(cleanup), contains('.limit(200)'));
      final residual = _helper(raw, 'srvCountDeletionPersonalResidual');
      expect(residual, contains('collection("notifications")'));
    });

    test('NOTIF-REG-03 dedupe marker family 가 그대로다 (§54)', () {
      for (final marker in [
        'fcmSent',
        'renewalNotifiedAt',
        'terminationCompletionNotifiedAt',
        'reminderSentDate',
        'reconfirmSentAt',
      ]) {
        expect(code, contains(marker), reason: '$marker 가 사라졌다');
      }
    });

    test('NOTIF-REG-04 억제 때 marker 는 세운다 (§56·§57)', () {
      final pc = _between(
          code, 'async function processContractRenewalChecks', 'export const');
      final sup = _between(pc, 'if (blocked) {', 'return "SUPPRESSED";');
      expect(sup, contains('terminationCompletionNotifiedAt: now'));
      // domain truth 는 건드리지 않는다.
      for (final bad in ['status:', 'wageStatus', 'terminationStatus']) {
        expect(sup, isNot(contains(bad)));
      }
    });

    test('NOTIF-REG-05 마감 자동취소 — 전이와 알림 문서가 한 transaction 이다 (§1·§22·§25 → RETRY-OVERLAP)', () {
      // [RETRY-OVERLAP 2026-10-27] 이전 불변식은 "알림은 cancelBatch commit **이후** 따로"였다.
      //   그 분리 때문에 commit 직후 중단되면 알림이 영구 유실됐고(재실행은 이미 AUTO_CANCELED 를
      //   보므로 다시 보내지 않는다), 겹친 실행은 같은 지원서를 두 번 취소·알림했다(LOCAL 재현).
      //   지금은 지원서별 transaction 하나가 현재 상태를 다시 읽고 전이와 알림 문서를 같이 쓴다.
      //   알림 쓰기가 실패하면 그 지원서는 이번 실행에서 취소되지 않고 다음 실행이 다시 한다
      //   (domain 이 '알림 없는 취소'로 커밋되지 않는다). 마감(부모)은 취소가 전부 성공한 뒤에만.
      // 부정 대조: 예전 post-commit 발송 경로가 남아 있지 않다.
      expect(
          RegExp(r'await Promise\.allSettled\(pendingNotifs\.map\(').allMatches(code).length,
          0);
      expect(code, isNot(contains('cancelBatch.update(appDoc.ref')));
      final h = _helper(code, 'srvExpiryCancelPending');
      final tx = _txBlock(h, 'srvPersistNotificationInTx(');
      expect(tx, contains('if (!cur || cur.status !== "PENDING") return false;'));
      expect(tx, contains('status: "AUTO_CANCELED"'));
      expect(_at(tx, 'srvDeletionBarrierExistsInTx('), lessThan(_at(tx, 'tx.update(')));
      expect(_at(tx, 'tx.update('), lessThan(_at(tx, 'srvPersistNotificationInTx(')));
      // 세 마감 경로가 모두 이 helper 를 지나고, 부모 마감은 실패 0 일 때만이다.
      // [.11] 공고 신청 마감 본문은 processTOExpiry 에서 srvTOApplicationDeadlineExpiry 로 옮겨졌다(POSTING-EXPIRY-CALL)
      for (final fn in ['processWorkDetailExpiry', 'processSlotWorkDetailExpiry', 'srvTOApplicationDeadlineExpiry']) {
        final b = _between(code, 'async function $fn(', '\n}\n');
        expect(b.contains('srvCancelPendingForExpiredTypes(') || b.contains('srvExpiryCancelPending('), isTrue,
            reason: '$fn 이 공용 취소 거래를 지나지 않는다');
        expect(b, contains('failed > 0'), reason: '$fn — 취소 실패 뒤에도 부모를 닫는다');
      }
    });

    test('NOTIF-REG-06 FCM-only 경로는 이번 범위가 아니다 (§9·§52)', () {
      // 외국인 승인/거절은 Firestore 문서 없이 직접 FCM 이다 — persistent
      // residue 대상이 아니므로 건드리지 않았다.
      expect(code, contains('sendEachForMulticast'));
    });
  });
}
