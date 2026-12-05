// [A4 ERR · R5 · 2026-12-04] Firebase 오류 코드 표(ApiCode) — 분류표·검출기와 같은 집합 · 기존 문자열 비교와 같은 답.
import 'package:ALfit/api/alfit_api.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_core/firebase_core.dart' show FirebaseException;
import 'package:flutter_test/flutter_test.dart';

import '../../tools/arch/error_scan.dart' show firebaseErrorCodes;

void main() {
  group('[A4-CODE] ApiCode 표', () {
    test('세 곳이 같은 집합 — ApiCode.all = 분류표 키 = 검출기 firebaseErrorCodes', () {
      expect(ApiCode.all, apiErrorKindByCode.keys.toSet());
      expect(ApiCode.all, firebaseErrorCodes);
      expect(ApiCode.all.length, 32);
    });

    test('기존 문자열 비교와 같은 답 — e.code == ApiCode.x ⇔ e.code == 문자열 · ApiError.hasCode 도 같다', () {
      for (final c in ApiCode.all) {
        final fx = FirebaseFunctionsException(code: c, message: 'm');
        final fs = FirebaseException(plugin: 'cloud_firestore', code: c, message: 'm');
        for (final other in ApiCode.all) {
          expect(fx.code == other, c == other);
          expect(ApiError.from(fx).hasCode(other), c == other, reason: 'functions $c vs $other');
          expect(ApiError.from(fs).hasCode(other), c == other, reason: 'firestore $c vs $other');
        }
        // ApiError 의 code 는 예외 code 그대로(종류보다 좁은 판정이 원문과 같다).
        expect(ApiError.from(fx).code, c);
        expect(ApiError.from(fs).code, c);
      }
    });

    test('종류가 코드보다 넓은 예 — denied 안에서 permission-denied 와 unauthenticated 를 hasCode 로 가른다', () {
      final pd = ApiError.from(FirebaseFunctionsException(code: ApiCode.permissionDenied, message: ''));
      final ua = ApiError.from(FirebaseFunctionsException(code: ApiCode.unauthenticated, message: ''));
      expect(pd.isDenied && ua.isDenied, isTrue);
      expect(pd.hasCode(ApiCode.permissionDenied), isTrue);
      expect(ua.hasCode(ApiCode.permissionDenied), isFalse);
    });

    test('Firebase 예외가 아닌 실패는 표의 코드가 아니다(unknown 만 겹침 — 타입 검사를 지우지 말 것)', () {
      expect(ApiError.from(StateError('x')).code, ApiCode.unknown);
      expect(ApiError.from(StateError('x')).hasCode(ApiCode.permissionDenied), isFalse);
    });
  });
}
