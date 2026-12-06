// [12-05 상태값 전수 · 재발 방지] 서버가 지원서에 쓰는 cancelReason ↔ 근로자 이유 사전(canonical 하나).
//   발견: BLACKLISTED · AUTO_EXPIRED · USER_DELETED · BUSINESS_DELETED · RESIGNATION/TERMINATION_EFFECTIVE 를
//   서버가 쓰는데 `ApplicationModel.workerEndReasonSentence` 에 없어 '취소된 지원이에요'로 떨어졌다.
//   그리고 공고 상세(job_posting_my_application)에 코드가 더 적은 사전 사본이 남아 같은 지원서가 화면마다 다른 문장이었다.
//   CRR-01 서버 `cancelReason: "X"` 리터럴 전부가 사전에 있다
//   CRR-02 변수로 넘어가는 코드(아래 표)도 서버 원문에 실제로 있고 사전에 있다
//   CRR-03 lib 에 cancelReason → 문장 사전 사본이 다시 생기지 않는다
import 'dart:io';

import 'package:ALfit/models/core/application_model.dart';
import 'package:flutter_test/flutter_test.dart';

/// 서버가 변수·인자로 cancelReason 에 넣는 코드 — (코드, 서버 원문에서 찾을 조각).
const _variableCodes = {
  'USER_CANCELED': '"USER_CANCELED"', // cancel.ts cancelReasonCode
  'SAME_DAY_CANCEL': '"SAME_DAY_CANCEL"',
  'ADMIN_CANCELED': '"ADMIN_CANCELED"',
  'WORK_DETAIL_EXPIRED': '"WORK_DETAIL_EXPIRED"', // scheduler_posting srvExpiryCancelPending
  'SLOT_WORK_DETAIL_EXPIRED': '"SLOT_WORK_DETAIL_EXPIRED"',
  'TO_EXPIRED': '"TO_EXPIRED"',
  'SCHEDULE_CONFLICT': 'reason: "SCHEDULE_CONFLICT"', // common/application.ts 자동 충돌 취소
  'RECRUIT_CLOSED': 'reason: "RECRUIT_CLOSED"', // 초대 철회(마감) o.reason
  'RESIGNATION_EFFECTIVE': r'cancelReason: `${exitKind}_EFFECTIVE`', // scheduler_contract
  'TERMINATION_EFFECTIVE': r'cancelReason: `${exitKind}_EFFECTIVE`',
};

String _serverSource() => Directory('functions/src')
    .listSync(recursive: true)
    .whereType<File>()
    .where((f) => f.path.endsWith('.ts'))
    .map((f) => f.readAsStringSync())
    .join('\n');

ApplicationModel _app(String reason) => ApplicationModel.tryFromMap({
      'uid': 'u', 'toId': 't', 'businessId': 'b', 'status': 'AUTO_CANCELED',
      'cancelReason': reason, 'workDate': {'_seconds': 1764892800, '_nanoseconds': 0},
      'appliedAt': {'_seconds': 1764806400, '_nanoseconds': 0},
    }, 'a')!;

const _generic = '취소된 지원이에요';

void main() {
  final src = _serverSource();

  test('CRR-01 서버 cancelReason 리터럴 전부가 근로자 이유 사전에 있다', () {
    final re = RegExp(r'cancelReason"?\]?\s*:\s*"([A-Z_]+)"');
    final codes = {for (final m in re.allMatches(src)) m.group(1)!};
    expect(codes.length, greaterThan(8), reason: '스캔이 비면 시험이 무의미하다');
    final unknown = [for (final c in codes) if (_app(c).workerEndReasonSentence == _generic) c]..sort();
    expect(unknown, isEmpty, reason: '서버가 쓰는데 근로자에게 막연한 문장으로만 보이는 코드');
  });

  test('CRR-02 변수 경로 코드도 서버에 있고 사전에 있다', () {
    for (final e in _variableCodes.entries) {
      expect(src.contains(e.value), isTrue, reason: '${e.key}: 서버 원문 조각이 사라짐 — 표를 갱신');
      expect(_app(e.key).workerEndReasonSentence, isNot(_generic), reason: e.key);
    }
  });

  test('CRR-03 이유 사전 사본 금지 — canonical 한 곳', () {
    final hits = <String>[];
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart') || f.path.replaceAll('\\', '/').endsWith('models/core/application_model.dart')) continue;
      final s = f.readAsStringSync();
      // 근로자 문장 사전의 지문: 같은 파일에 이유 코드 case 가 3개 이상
      final n = RegExp(r"case '(USER_CANCELED|SAME_DAY_CANCEL|ADMIN_CANCELED|SCHEDULE_CONFLICT|TO_EXPIRED|TO_DELETED|WORK_DETAIL_EXPIRED)'").allMatches(s).length;
      if (n >= 3) hits.add(f.path);
    }
    expect(hits, isEmpty, reason: '이유 → 문장 사본은 한쪽만 고쳐진다');
  });

  // [12-05 슬롯 status 주인] open/full 판정은 카운터를 센 서버 트랜잭션(srvSyncSlotCountersTx) 하나.
  //   앱이 두 번째 writer 가 되지 않는다(이전: 확정 취소 뒤 관리자 세션만 낙관적 재계산 · 근로자는 rules 거부 무음).
  test('SSO-01 앱은 슬롯 open/full 을 쓰지 않는다 · 서버 주인은 그대로', () {
    final hits = <String>[];
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart')) continue;
      final s = f.readAsStringSync();
      if (RegExp(r"\?\s*'full'\s*:\s*'open'").hasMatch(s) || s.contains('_recalculateSlotStatus')) hits.add(f.path);
    }
    expect(hits, isEmpty);
    expect(src.contains('const nextSlotStatus = confirmed >= slotRequired ? "full" : "open";'), isTrue,
        reason: '서버 주인(srvSyncSlotCountersTx)의 판정이 사라지면 이 시험의 전제가 깨진다');
  });
}
