import '../services/read_bundle_hub.dart';
import 'api_fn.dart';
import 'generated/api_fns.dart';

// [A2 CALL · 2026-12-03] 화면 첫 진입 미리 받기 — 창구 안의 읽기 묶음 입구.
//   항목은 영역 메서드의 `…Item(data)` 로 만든다(이름 오타 0). 묶음 대상이 아닌 이름은 받지 않는다(ArgumentError) —
//   서버가 묶음 전체를 invalid-argument 로 거절해 첫 화면이 통째로 개별 경로로 떨어지는 것을 막는다.
class ReadBundleApi {
  const ReadBundleApi();

  /// 묶음 대상 이름 전부(명세 · 서버 srvRbHandler 허용 목록과 같다).
  static final Set<String> bundleNames = {
    for (final f in ApiFns.all)
      if (f.routesViaBundle) f.name,
  };

  ReadBundleHandle prefetch(List<ReadBundleItem> items,
      {List<ReadBundleDerived> derived = const [],
      String perfCall = 'readBundle',
      bool individualFallback = true,
      void Function(Map<String, Map<String, dynamic>> derived)? onDerived}) {
    final bad = [
      for (final it in items)
        if (!bundleNames.contains(it.fn)) it.fn,
    ];
    if (bad.isNotEmpty) throw ArgumentError.value(bad, 'items', '묶음 대상이 아닌 이름');
    return ReadBundleHub.instance.prefetch(items,
        derived: derived, perfCall: perfCall, individualFallback: individualFallback, onDerived: onDerived);
  }

  /// 변경 뒤 이 이름들의 미리 받은 결과를 버린다(ReadBundleHub.invalidate 그대로).
  void invalidate(Iterable<ApiFn> fns) => ReadBundleHub.instance.invalidate(fns.map((f) => f.name));
}
