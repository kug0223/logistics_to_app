// [A2 CALL · 2026-12-03] 서버 함수 하나의 호출 명세 — 창구(AlfitApi)가 이 값 하나로 경로·시간·묶음·무효화를 정한다.
//   값은 tools/api_gen/alfit_api_spec.tsv(정본)에서 생성된 lib/api/generated/api_fns.dart 에만 있다.

/// 창구 영역 — 서버 도메인 파일과 같은 이름(read_bundle · 공통 읽기는 home).
enum ApiDomain { posting, application, attendance, wage, contract, business, auth, profile, notification, stats, home }

/// 읽기는 응답이 도착했을 때 세션이 바뀌었으면 버린다. 쓰기는 서버에서 이미 반영됐으니 결과를 그대로 돌려준다.
enum ApiKind { read, write }

/// 묶음 경로.
enum ApiBundle {
  /// 개별 호출만.
  none,

  /// 읽기 묶음(callableGetReadBundle) 경유 — 서버 srvRbHandler 허용 목록에 있는 이름.
  bundle,

  /// 묶음 전용 이름 — 묶음이 없을 때는 [ApiFn.individualFn] 을 개별로 부른다.
  only,

  /// 묶음 허브 자신이 부르는 함수(callableGetReadBundle · 홈 묶음) — 영역 메서드를 만들지 않는다.
  hub,
}

class ApiFn {
  const ApiFn(
    this.name, {
    required this.domain,
    required this.kind,
    required this.timeoutSec,
    this.bundle = ApiBundle.none,
    this.individualFn,
    this.invalidates = const [],
  });

  /// 서버 export 이름(묶음 전용이면 묶음 항목 이름).
  final String name;
  final ApiDomain domain;
  final ApiKind kind;

  /// 직접 호출 시간 한도(초). 호출부가 다른 값을 쓰던 곳은 메서드의 `timeout:` 으로 넘긴다.
  final int timeoutSec;
  final ApiBundle bundle;

  /// [ApiBundle.only] 일 때 묶음 없이 같은 응답을 주는 개별 함수.
  final String? individualFn;

  /// 성공 뒤 버릴 읽기 묶음 이름들(ReadBundleHub.invalidate).
  final List<String> invalidates;

  bool get isRead => kind == ApiKind.read;

  /// 창구가 읽기 묶음으로 보낼 수 있는 이름인가.
  bool get routesViaBundle => bundle == ApiBundle.bundle || bundle == ApiBundle.only;

  /// 개별(직접) 호출 때 부를 서버 이름.
  String get directName => individualFn ?? name;

  Duration get timeout => Duration(seconds: timeoutSec);

  @override
  String toString() => 'ApiFn($name)';
}
