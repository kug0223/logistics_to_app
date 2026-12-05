// [R6 J15 · 2026-12-04] 출근 기록 확인 — 확인 실패를 '기록 없음(false)'으로 접지 않는다.
//   관리자(hasAttendanceRecord) · 근로자(workerHasAttendanceRecord) 모두
//   성공 true / 성공 false / denied / timeout / 응답 꼴(hasRecord 없음·다른 타입) 을 나눈다.
//   소비처: 성공 false 일 때만 확정취소가 열리고, 실패면 취소(쓰기) 대신 국소 재조회 → 재조회 false 뒤 정상 경로.
import 'dart:async';
import 'dart:io';

import 'package:ALfit/api/alfit_api.dart';
import 'package:ALfit/services/firestore_service.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter_test/flutter_test.dart';

typedef _Check = Future<ApiResult<bool>> Function();

void main() {
  final calls = <String>[];

  void answer(FutureOr<Object?> Function() f) {
    ApiTransport.instance.debugInvoker = (fn, data, timeout) async {
      calls.add(fn);
      return await f();
    };
  }

  setUp(calls.clear);
  tearDown(ApiTransport.instance.debugReset);

  final paths = <String, _Check>{
    '관리자': () => FirestoreService.adminAttendanceRecordCheck('app1', businessId: 'b1'),
    '근로자': () => FirestoreService.workerAttendanceRecordCheck('app1'),
  };

  paths.forEach((who, check) {
    group('[R6 J15] $who 출근 기록 확인', () {
      test('성공 true → ApiOk(true)', () async {
        answer(() => {'hasRecord': true});
        final r = await check();
        expect(r, isA<ApiOk<bool>>());
        expect(r.valueOrNull, isTrue);
      });

      test('성공 false → ApiOk(false) — 이것만 기록없음 경로', () async {
        answer(() => {'hasRecord': false});
        final r = await check();
        expect(r, isA<ApiOk<bool>>());
        expect(r.valueOrNull, isFalse);
      });

      test('denied → 실패(false 아님)', () async {
        answer(() => throw FirebaseFunctionsException(code: 'permission-denied', message: 'x'));
        final r = await check();
        expect(r, isA<ApiFailure<bool>>());
        expect(r.errorOrNull!.kind, ApiErrorKind.denied);
        expect(r.valueOrNull, isNull);
      });

      test('timeout → 실패(false 아님)', () async {
        answer(() => throw TimeoutException('t'));
        final r = await check();
        expect(r, isA<ApiFailure<bool>>());
        expect(r.errorOrNull!.kind, ApiErrorKind.transient);
      });

      test('연결 끊김 → 실패(false 아님)', () async {
        answer(() => throw const SocketException('x'));
        final r = await check();
        expect(r, isA<ApiFailure<bool>>());
      });

      for (final bad in <Object?>[<String, dynamic>{}, {'hasRecord': null}, {'hasRecord': 'false'}, {'hasRecord': 0}]) {
        test('응답 꼴 이상 $bad → 실패(unexpected · false 아님)', () async {
          answer(() => bad);
          final r = await check();
          expect(r, isA<ApiFailure<bool>>(), reason: '$bad');
          expect(r.errorOrNull!.kind, ApiErrorKind.unexpected);
        });
      }

      test('실패 뒤 재조회 false → 정상(기록없음) 경로', () async {
        var n = 0;
        answer(() {
          n++;
          if (n == 1) throw TimeoutException('t');
          return {'hasRecord': false};
        });
        expect(await check(), isA<ApiFailure<bool>>());
        final again = await check();
        expect(again.valueOrNull, isFalse);
        expect(n, 2);
      });
    });
  });

  test('[R6 J15] hasRecordOf — bool 만 통과', () {
    expect(FirestoreService.hasRecordOf({'hasRecord': true}, 'f'), isTrue);
    expect(FirestoreService.hasRecordOf({'hasRecord': false}, 'f'), isFalse);
    expect(() => FirestoreService.hasRecordOf({}, 'f'), throwsA(isA<ApiUnexpectedShape>()));
  });

  group('[R6 J15] 소비처 구조 — 실패 중 취소·쓰기 0', () {
    String read(String p) => File(p).readAsStringSync().replaceAll(String.fromCharCode(13), '');

    test('관리자 상세: 성공 false 일 때만 확정취소 · 실패면 재확인 버튼(취소 호출 없음)', () {
      final d = read('lib/widgets/dialogs/worker_detail_dialog.dart');
      final a = read('lib/widgets/dialogs/worker_detail_dialog_actions.dart');
      expect(d, contains('case ApiFailure<bool>():\n        _hasAttendance = null;\n        _attendanceCheckFailed = true;'));
      expect(d, isNot(contains('results[3] as bool?')));
      expect(a, contains('final canCancel = _hasAttendance == false &&'));
      final failBranch = a.substring(a.indexOf('if (_attendanceCheckFailed) {'), a.indexOf('return _buildDialogButton(\n                      label: \'확정취소\''));
      expect(failBranch, contains('onTap: _recheckAttendance'));
      expect(failBranch, isNot(contains('_cancelConfirmation')));
    });

    test('근로자 지원창: 실패 id 는 취소 대신 재확인 · 실패를 기록없음으로 접지 않음', () {
      final d = read('lib/widgets/dialogs/apply/apply_work_dialog.dart');
      final c = read('lib/widgets/dialogs/apply/apply_work_dialog_content.dart');
      expect(d, contains('case ApiFailure<bool>():\n        _attendanceCheckFailedIds.add(id);'));
      expect(d, isNot(contains('if (hasRecord) _hasAttendanceIds.add(id);')));
      expect(c, contains('_attendanceCheckFailedIds.contains(application.id)\n                      ? () => _recheckAttendance(application.id)'));
    });

    test('서비스: catch → false 경로 없음', () {
      final s = read('lib/services/firestore_service.dart');
      expect(s, isNot(contains("data['hasRecord'] as bool? ?? false")));
      expect(s, isNot(contains('judgment-pending: J15')));
    });
  });
}
