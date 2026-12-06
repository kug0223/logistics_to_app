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
    // 허용: 읽기 실패 안내 · 묶음 거절 집계 분기(예외가 아니라 성공 0건 결과)
    bool allowed(String path, String line) =>
        line.contains('불러오는') ||
        (path.endsWith('work_applicants_dialog_batch.dart') && line.trim() == "ToastHelper.showError('거절 처리 중 오류가 발생했습니다');");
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
}
