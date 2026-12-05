// [A1 BIZ] BusinessScope.resolve 4단계 규칙.
import 'package:ALfit/business_scope/scope_resolver.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const two = ['A', 'B'];

  group('[A1-R] BusinessScope.resolve', () {
    test('R1 대상 사업장이 있으면 지금 보는 사업장보다 우선한다', () {
      expect(BusinessScope.resolve(targetBusinessId: 'B', focusId: 'A', scopeIds: two),
          const ScopeResolution(ScopeSource.target, 'B'));
    });

    test('R1b 대상은 목록 밖이어도 그것으로 연다(대상 우선 · 서버가 인가)', () {
      expect(BusinessScope.resolve(targetBusinessId: 'Z', focusId: 'A', scopeIds: two),
          const ScopeResolution(ScopeSource.target, 'Z'));
    });

    test('R1c 빈 문자열 대상은 대상 없음으로 본다', () {
      expect(BusinessScope.resolve(targetBusinessId: '', focusId: 'A', scopeIds: two).source,
          ScopeSource.focus);
    });

    test('R2 대상이 없으면 지금 보는 사업장', () {
      expect(BusinessScope.resolve(focusId: 'B', scopeIds: two),
          const ScopeResolution(ScopeSource.focus, 'B'));
    });

    test('R2b 범위 밖 focus 는 무시한다', () {
      expect(BusinessScope.resolve(focusId: 'Z', scopeIds: two).source, ScopeSource.pick);
      expect(BusinessScope.resolve(focusId: 'Z', scopeIds: const ['A']),
          const ScopeResolution(ScopeSource.single, 'A'));
    });

    test('R3 사업장 1개면 그것', () {
      expect(BusinessScope.resolve(scopeIds: const ['A']),
          const ScopeResolution(ScopeSource.single, 'A'));
    });

    test('R4 여럿 · 대상/focus 없음 — 전체 지원 화면은 전체, 아니면 고르기(조용히 첫 사업장 0)', () {
      expect(BusinessScope.resolve(scopeIds: two, supportsAll: true),
          const ScopeResolution(ScopeSource.all));
      final r = BusinessScope.resolve(scopeIds: two);
      expect(r.needsPick, isTrue);
      expect(r.businessId, isNull);
    });

    test('R5 범위가 비면 none', () {
      expect(BusinessScope.resolve(scopeIds: const []).source, ScopeSource.none);
      expect(BusinessScope.resolve(scopeIds: const [], supportsAll: true).source, ScopeSource.none);
    });
  });
}
