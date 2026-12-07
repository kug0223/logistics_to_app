// [12-06 실기기3 D1] 관리자 확정이 서버에서 '신분증 확인이 필요합니다'로 거절됐는데 화면은 '확정 처리 중 오류가 발생했습니다'만
//   보였다 — 무엇을 해야 하는지 알 수 없었다. 같은 꼴(catch 에서 고정 문구로 서버 사유를 버림) 20곳을 공용
//   actionErrorMessage(보여도 되는 서버 문장 · 아니면 fallback)로 옮겼다. 읽기 실패('불러오는 중')는 일반 문구가 맞아 제외.
import 'dart:io';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ALfit/utils/server_reject_codes.dart';

void main() {
  test('AER-1 서버 거절 사유(한국어 문장)는 그대로 보인다', () {
    final e = FirebaseFunctionsException(code: 'failed-precondition', message: '신분증 확인이 필요합니다.');
    expect(actionErrorMessage(e, fallback: '확정 처리 중 오류가 발생했습니다'), '신분증 확인이 필요합니다.');
  });

  test('AER-2 결과 모름(시간 초과)·내부 오류는 fallback', () {
    for (final code in ['deadline-exceeded', 'internal', 'unavailable']) {
      final e = FirebaseFunctionsException(code: code, message: '신분증 확인이 필요합니다.');
      expect(actionErrorMessage(e, fallback: 'F'), 'F', reason: code);
    }
    expect(actionErrorMessage(StateError('x'), fallback: 'F'), 'F');
  });

  test('AER-3 구조: catch 의 실패 토스트가 고정 문구로 서버 사유를 버리지 않는다', () {
    final fixed = RegExp(r"showError\('[^']*중 오류가 발생했습니다'\)|\?\? '[^']*오류가 발생했습니다'");
    // 허용: 읽기 실패 안내만. [12-07 B4] 묶음 거절 집계 분기 예외는 없앴다 — 건별 '이름 · 사유'(BatchOutcome)로 바뀜.
    bool allowed(String path, String line) => line.contains('불러오는');
    final hits = <String>[];
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      final path = f.path.replaceAll('\\', '/');
      final lines = f.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        if (fixed.hasMatch(lines[i]) && !allowed(path, lines[i])) hits.add('$path:${i + 1}: ${lines[i].trim()}');
      }
    }
    expect(hits, isEmpty, reason: '서버 사유를 버리는 고정 실패 문구 — actionErrorMessage(e, fallback: …) 를 쓴다');
  });

  group('AER-4 일괄 루프 건별 catch 는 사유를 남긴다', () {
    test('AER-4a 양성 고정: 옛 꼴 셋(급여 취소 · 계약 발송 processOne · 일괄 거절)을 잡는다', () {
      expect(batchCatchesDroppingReason(_oldWageCancel), [5]);
      expect(batchCatchesDroppingReason(_oldDispatch), [5]);
      expect(batchCatchesDroppingReason(_oldReject), [5]);
    });

    test('AER-4b 음성 고정: 공용 사유 처리 · Future.wait 밖 bool 도우미 · 사유 붙인 이름 목록은 세지 않는다', () {
      expect(batchCatchesDroppingReason(_newBatch), isEmpty);
      expect(batchCatchesDroppingReason(_plainBool), isEmpty);
      expect(batchCatchesDroppingReason(_wageNames), isEmpty);
    });

    test('AER-4c 제품 코드: 화면·위젯·서비스(데이터 계층 firestore/ 제외)에 사유를 버리는 건별 catch 가 없다', () {
      // firestore/ 는 내부 문서 id 묶음 실패를 모아 다시 던진다(to_firestore 슬롯 마감 갱신) — 사람 이름·사유 목록이 아니다.
      final hits = <String>[];
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
        final path = f.path.replaceAll(r'\', '/');
        if (path.contains('lib/services/firestore/')) continue;
        final src = f.readAsStringSync().replaceAll('\r\n', '\n');
        for (final line in batchCatchesDroppingReason(src)) {
          hits.add('$path:$line');
        }
      }
      expect(hits, isEmpty, reason: '건별 실패는 BatchOutcome.failWith(또는 actionErrorMessage 계열)로 사유를 남긴다');
    });
  });
}

// ── AER-4 스캐너 ─────────────────────────────────────────────────────────
//   [12-07 B4] 일괄 루프의 건별 catch 가 실패를 결과(false · 'failed' · success: false · fail…++ · fail….add)로만
//   남기고 예외(e)의 사유를 버리면 화면은 'n명 실패'만 보인다(D1 · D4-1 · 개념 지도 C4 같은 뿌리).
//   규칙: 실패 표식이 있는 catch 본문은 공용 사유 처리(BatchOutcome.failWith · actionErrorMessage 계열)를 쓰거나 rethrow 한다.
//   'return false;' 는 흔한 꼴이라 `Future.wait(` 괄호 안 catch 에서만 표식으로 센다.
final _failMark = RegExp(r"return 'failed'|success: false|\bfail(?:ed|Count)\+\+|\bfail\w*\.add\(");
final _reasonUse = RegExp(r"\.failWith\(|[aA]ctionErrorMessage\(|batchItemErrorMessage\(|adminActionFailureMessage\(|\brethrow\b");

String _braceBlock(String src, int from) {
  final open = src.indexOf('{', from);
  if (open < 0) return '';
  var depth = 0;
  for (var k = open; k < src.length; k++) {
    final c = src[k];
    if (c == '{') depth++;
    if (c == '}' && --depth == 0) return src.substring(open, k + 1);
  }
  return src.substring(open);
}

/// 사유를 버리는 건별 catch 의 줄 번호(1부터).
List<int> batchCatchesDroppingReason(String src) {
  final hits = <int>[];
  for (final m in RegExp(r'(?:on \w+ )?catch \(').allMatches(src)) {
    final body = _braceBlock(src, m.end);
    final wait = src.lastIndexOf('Future.wait(', m.start);
    final between = wait < 0 ? '' : src.substring(wait, m.start);
    final inWait = wait >= 0 && '('.allMatches(between).length > ')'.allMatches(between).length;
    final marked = _failMark.hasMatch(body) || (inWait && body.contains('return false;'));
    if (marked && !_reasonUse.hasMatch(body)) hits.add('\n'.allMatches(src.substring(0, m.start)).length + 1);
  }
  return hits;
}

// 양성(옛 꼴) — 급여 취소 · 계약 발송 processOne · 일괄 거절.
const _oldWageCancel = '''
final r = await Future.wait(ids.map((appId) async {
  try {
    await call(appId);
    return (success: true, appId: appId);
  } catch (e) {
    debugPrint('x');
    return (success: false, appId: appId);
  }
}));
''';
const _oldDispatch = '''
Future<String> processOne(ApplicationModel app) async {
  try {
    await send(app);
    return 'sent';
  } catch (e) {
    return 'failed';
  }
}
''';
const _oldReject = '''
final r = await Future.wait(ids.map((id) async {
  try {
    await reject(id);
    return true;
  } catch (e) {
    return false;
  }
}));
''';
// 음성 — 공용 사유 처리 · Future.wait 밖 bool 도우미 · 사유를 붙인 이름 목록.
const _newBatch = '''
await Future.wait(ids.map((id) async {
  try {
    await reject(id);
    outcome.done(id);
  } catch (e) {
    outcome.failWith(id, name: nameOf(id), error: e, fallback: applicantRejectFailedMessage);
  }
}));
''';
const _plainBool = '''
Future<bool> exists(String id) async {
  try {
    return await read(id) != null;
  } catch (e) {
    return false;
  }
}
''';
const _wageNames = r'''
final r = await Future.wait(ids.map((id) async {
  try {
    await confirm(id);
  } catch (e) {
    failedNames.add('$name · ${wageActionErrorMessage(e, action: '급여 확정')}');
  }
}));
''';
