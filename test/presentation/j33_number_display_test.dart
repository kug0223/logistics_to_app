// [R6-T1b J33 · 2026-12-04] 전화·사업자번호 표시 — DisplayFormat 한 곳.
//   전화: 02 9/10자리 · 010 · 빈 값 · 구분자. PDF 명단도 같은 규칙(손 자르기 삭제).
//   사업자번호: 0/3/5/9/10/11자리 — 10자리 **초과**는 자르지 않는다(정상 번호처럼 보이지 않게) · 원본 숫자 보존.
import 'dart:io';

import 'package:ALfit/models/core/business_model.dart';
import 'package:ALfit/presentation/money_format.dart';
import 'package:flutter_test/flutter_test.dart';

BusinessModel _biz(String no) => BusinessModel(
      id: 'b1',
      businessNumber: no,
      name: 'B',
      category: 'c',
      subCategory: 's',
      address: 'a',
      latitude: 0,
      longitude: 0,
      ownerId: 'o',
      createdAt: DateTime.utc(2026, 1, 1),
    );

void main() {
  group('전화번호', () {
    test('02 9/10자리 · 010 · 031 · 구분자 · 그 밖은 그대로', () {
      expect(DisplayFormat.phone('021234567'), '02-123-4567');
      expect(DisplayFormat.phone('0212345678'), '02-1234-5678');
      expect(DisplayFormat.phone('01012345678'), '010-1234-5678');
      expect(DisplayFormat.phone('010 1234 5678'), '010-1234-5678');
      expect(DisplayFormat.phone('0311234567'), '031-123-4567');
      expect(DisplayFormat.phone('12345'), '12345');
      expect(DisplayFormat.phoneOrDash(''), '-');
      expect(DisplayFormat.phoneOrDash(null), '-');
    });
    test('PDF 명단은 손 자르기 없이 DisplayFormat 에 위임한다', () {
      final src = File('lib/utils/attendance_list_pdf.dart').readAsStringSync();
      expect(src.contains('static String _formatPhone(String phone) => DisplayFormat.phoneOrDash(phone);'), isTrue);
      expect(src.contains('digits.substring(0, 3)'), isFalse);
    });
  });

  group('사업자번호', () {
    test('0/3/5/9/10/11자리', () {
      expect(DisplayFormat.businessNumber(''), '');
      expect(DisplayFormat.businessNumber('123'), '123-');
      expect(DisplayFormat.businessNumber('12345'), '123-45-');
      expect(DisplayFormat.businessNumber('123456789'), '123-45-6789');
      expect(DisplayFormat.businessNumber('1234567890'), '123-45-67890');
      expect(DisplayFormat.businessNumber('123-45-67890'), '123-45-67890');
      expect(DisplayFormat.businessNumber('12345678901'), '12345678901', reason: '초과 자리를 잘라 정상 번호처럼 보이면 안 된다');
    });
    test('모델 표시 = 같은 규칙(원본 숫자 보존 · 저장값 불변)', () {
      final b = _biz('12345678901');
      expect(b.formattedBusinessNumber, '12345678901');
      expect(b.businessNumber, '12345678901');
      expect(_biz('1234567890').formattedBusinessNumber, '123-45-67890');
      expect(_biz('123456789').formattedBusinessNumber, '123-45-6789');
    });
  });
}
