import 'package:flutter/foundation.dart';

// 사업장 선택형 화면을 어느 사업장으로 열지 정하는 규칙 하나.
//
//   1. 대상(근무자·지원서·공고·알림·근태·미처리 항목)의 사업장이 있으면 그것.
//   2. 없으면 AdminBusinessContext.focusId(탭에서 보고 있던 사업장) — 범위 안일 때만.
//   3. 볼 수 있는 사업장이 1개면 그것.
//   4. 그래도 없으면 '전체'를 지원하는 화면은 전체, 아니면 고르게 한다(공통 선택 시트).
//      조용히 첫 사업장·직전 사업장으로 열지 않는다.

enum ScopeSource { target, focus, single, all, pick, none }

@immutable
class ScopeResolution {
  final ScopeSource source;

  /// 열 사업장. [ScopeSource.all] · [ScopeSource.pick] · [ScopeSource.none] 이면 null.
  final String? businessId;

  const ScopeResolution(this.source, [this.businessId]);

  bool get needsPick => source == ScopeSource.pick;

  @override
  bool operator ==(Object other) =>
      other is ScopeResolution && other.source == source && other.businessId == businessId;

  @override
  int get hashCode => Object.hash(source, businessId);

  @override
  String toString() => 'ScopeResolution($source, $businessId)';
}

class BusinessScope {
  BusinessScope._();

  /// [targetBusinessId] 대상의 사업장 · [focusId] 지금 보고 있던 사업장 ·
  /// [scopeIds] 이 화면이 다룰 수 있는 사업장 · [supportsAll] 화면이 '전체'를 보여 줄 수 있는가.
  static ScopeResolution resolve({
    String? targetBusinessId,
    String? focusId,
    required List<String> scopeIds,
    bool supportsAll = false,
  }) {
    if (targetBusinessId != null && targetBusinessId.isNotEmpty) {
      return ScopeResolution(ScopeSource.target, targetBusinessId);
    }
    if (focusId != null && scopeIds.contains(focusId)) {
      return ScopeResolution(ScopeSource.focus, focusId);
    }
    if (scopeIds.length == 1) return ScopeResolution(ScopeSource.single, scopeIds.first);
    if (scopeIds.isEmpty) return const ScopeResolution(ScopeSource.none);
    if (supportsAll) return const ScopeResolution(ScopeSource.all);
    return const ScopeResolution(ScopeSource.pick);
  }
}
