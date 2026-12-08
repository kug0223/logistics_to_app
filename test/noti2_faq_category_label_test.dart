// [NOTI2 C3 · 2026-12-08] 슈퍼관리자 FAQ 관리 — 분류 이름은 **표시할 때만** 앞 이모지를 뗀다.
//   근거: records/requests/NOTI1_followup_1.md §3 (C3 표시만 · category 원값 · 그룹 키 · 비교 · controller · 저장 유지 · 재시드 0).
//     F2-01 표시 함수 — 앞 이모지·기호·공백만 떼고 글자·숫자·괄호는 남긴다 · 다 떼면 비는 값은 원문
//     F2-02 화면 원문 — 헤더 제목 · 분류 chip · 삭제 확인은 표시 함수를 거치고, 원값 경로(그룹 · 비교 · controller · 저장)는 그대로
import 'dart:io';

import 'package:ALfit/screens/super_admin/help_faq_management_screen.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('F2-01 faqCategoryLabel — 표시용 앞 이모지 제거', () {
    expect(faqCategoryLabel('\u{1F4CB} 공고 & 지원'), '공고 & 지원');
    expect(faqCategoryLabel('\u{23F0} 출퇴근 · 근태'), '출퇴근 · 근태');
    expect(faqCategoryLabel('\u{1F4B0}\u{FE0F}  급여'), '급여');
    expect(faqCategoryLabel('공고 & 지원'), '공고 & 지원');
    expect(faqCategoryLabel('1. 가입'), '1. 가입');
    expect(faqCategoryLabel('(관리자) 계약서'), '(관리자) 계약서');
    expect(faqCategoryLabel('FAQ'), 'FAQ');
    expect(faqCategoryLabel('\u{1F4CB}'), '\u{1F4CB}');
  });

  test('F2-02 화면 — 표시만 바꾸고 원값 경로는 그대로', () {
    final src = File('lib/screens/super_admin/help_faq_management_screen.dart').readAsStringSync();
    expect(src.contains('TextLayout.keepWords(isHeader ? faqCategoryLabel(item.category) : item.question)'), isTrue);
    expect(src.contains('faqCategoryLabel(cat),'), isTrue);
    expect(src.contains(r'"${item.isHeader ? faqCategoryLabel(item.category) : item.question}"을(를) 삭제할까요?'), isTrue);
    // 원값 경로
    expect(src.contains('.map((i) => i.category)'), isTrue);
    expect(src.contains('_categoryCtrl.text == cat;'), isTrue);
    expect(src.contains('setState(() => _categoryCtrl.text = cat)'), isTrue);
    expect(src.contains('TextEditingController(text: item?.category ?? \'\')'), isTrue);
    expect(src.contains('category: category,'), isTrue);
    expect(RegExp(r'_categoryCtrl\.text\s*=\s*faqCategoryLabel').hasMatch(src), isFalse);
  });
}
