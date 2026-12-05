// [A2 CALL · 2026-12-03] 창구 생성기 본체 — 명세(alfit_api_spec.tsv) → lib/api/generated/*.dart.
//   순수 함수(파일 입출력 없음): 시험(test/api/api_codegen_drift_test.dart)이 같은 함수로 다시 만들어 커밋본과 비교한다.
//   인자·반환은 지금 호출부와 같은 꼴(Map<String, dynamic>) — 타입 모델은 ③ 도메인별로 들인다.

const String kSpecPath = 'tools/api_gen/alfit_api_spec.tsv';
const String kGeneratedDir = 'lib/api/generated';

/// 영역 순서 = ApiDomain enum 순서(lib/api/api_fn.dart).
const List<String> kDomains = [
  'posting', 'application', 'attendance', 'wage', 'contract', 'business', 'auth', 'profile', 'notification', 'stats',
  'home',
];

class SpecRow {
  SpecRow(this.fn, this.domain, this.kind, this.timeout, this.bundle, this.individualFn, this.invalidates);
  final String fn;
  final String domain;
  final String kind;
  final int timeout;

  /// none | bundle | only | hub
  final String bundle;
  final String? individualFn;
  final List<String> invalidates;

  /// 영역 메서드 이름 — 앞의 `callable` 을 떼고 첫 글자를 소문자로.
  String get method {
    var m = fn;
    if (m.startsWith('callable') && m.length > 8 && m[8].toUpperCase() == m[8]) m = m.substring(8);
    return m[0].toLowerCase() + m.substring(1);
  }
}

List<SpecRow> parseSpec(String tsv) {
  final out = <SpecRow>[];
  final seen = <String>{};
  var header = true;
  for (final raw in tsv.split('\n')) {
    final l = raw.trimRight();
    if (l.isEmpty || l.startsWith('#')) continue;
    if (header) {
      header = false;
      if (l != 'fn\tdomain\tkind\ttimeout\tbundle\tinvalidates') throw FormatException('명세 머리줄이 다르다: $l');
      continue;
    }
    final c = l.split('\t');
    if (c.length != 6) throw FormatException('열 수가 6 이 아니다: $l');
    final fn = c[0];
    if (!RegExp(r'^[a-z][A-Za-z0-9]*$').hasMatch(fn)) throw FormatException('함수 이름 꼴: $fn');
    if (!seen.add(fn)) throw FormatException('같은 함수가 두 번: $fn');
    if (!kDomains.contains(c[1])) throw FormatException('모르는 영역: ${c[1]} ($fn)');
    if (c[2] != 'read' && c[2] != 'write') throw FormatException('kind 는 read|write: $fn');
    final t = int.parse(c[3]);
    String bundle;
    String? individual;
    if (c[4] == '-') {
      bundle = 'none';
    } else if (c[4] == 'bundle' || c[4] == 'hub') {
      bundle = c[4];
    } else if (c[4].startsWith('only>')) {
      bundle = 'only';
      // [J10] `only>-` = 개별 대체 callable 없음(묶음이 없거나 실패하면 앱이 직접 읽는다).
      final ind = c[4].substring(5);
      if (ind.isEmpty) throw FormatException('only> 뒤가 비었다(대체 없음은 only>-): $fn');
      individual = ind == '-' ? null : ind;
    } else {
      throw FormatException('bundle 값: ${c[4]} ($fn)');
    }
    if ((bundle == 'bundle' || bundle == 'only') && c[2] != 'read') throw FormatException('묶음은 읽기만: $fn');
    final inv = c[5] == '-' ? <String>[] : c[5].split('+');
    out.add(SpecRow(fn, c[1], c[2], t, bundle, individual, inv));
  }
  final bundled = {for (final r in out) if (r.bundle == 'bundle' || r.bundle == 'only') r.fn};
  for (final r in out) {
    for (final i in r.invalidates) {
      if (!bundled.contains(i)) throw FormatException('invalidates 는 묶음 이름만: $i (${r.fn})');
    }
  }
  return out;
}

String _cap(String s) => s[0].toUpperCase() + s.substring(1);
String _className(String domain) => '${_cap(domain)}Api';

const String _header = '// 생성 파일 — 손으로 고치지 않는다. 정본: tools/api_gen/alfit_api_spec.tsv\n'
    '// 다시 만들기: dart run tools/api_gen/gen_alfit_api.dart (test/api/api_codegen_drift_test.dart 가 대조)\n';

String _kindKo(SpecRow r) => r.kind == 'read' ? '읽기' : '쓰기';

String _bundleKo(SpecRow r) => switch (r.bundle) {
      'bundle' => ' · 묶음 경유',
      'only' => r.individualFn == null ? ' · 묶음 전용(개별 대체 없음 · 실패 시 앱 직접 읽기)' : ' · 묶음 전용(개별 대체 ${r.individualFn})',
      'hub' => ' · 묶음 허브 내부',
      _ => '',
    };

/// 생성 결과: 저장소 기준 경로 → 내용.
Map<String, String> generateAlfitApi(String specTsv) {
  final rows = parseSpec(specTsv);
  final out = <String, String>{};

  // ── 명세 표 ──
  final fns = StringBuffer(_header)
    ..writeln()
    ..writeln("import '../api_fn.dart';")
    ..writeln()
    ..writeln('/// 앱이 부르는 서버 함수 전부(${rows.length}). 창구 밖에서 이름 문자열을 쓰지 않는다.')
    ..writeln('abstract final class ApiFns {');
  for (final r in rows) {
    fns.writeln('  /// ${_kindKo(r)} · ${r.timeout}초${_bundleKo(r)}');
    final args = <String>[
      "'${r.fn}'",
      'domain: ApiDomain.${r.domain}',
      'kind: ApiKind.${r.kind}',
      'timeoutSec: ${r.timeout}',
      if (r.bundle != 'none') 'bundle: ApiBundle.${r.bundle}',
      if (r.individualFn != null) "individualFn: '${r.individualFn}'",
      if (r.invalidates.isNotEmpty) 'invalidates: [${r.invalidates.map((i) => "'$i'").join(', ')}]',
    ];
    fns.writeln('  static const ApiFn ${r.fn} = ApiFn(${args.join(', ')});');
  }
  fns
    ..writeln()
    ..writeln('  static const List<ApiFn> all = [')
    ..writeln(rows.map((r) => '    ${r.fn},').join('\n'))
    ..writeln('  ];')
    ..writeln('}');
  out['$kGeneratedDir/api_fns.dart'] = fns.toString();

  // ── 영역 클래스 ──
  for (final d in kDomains) {
    final list = rows.where((r) => r.domain == d && r.bundle != 'hub').toList();
    final methods = <String>{};
    final hasBundle = list.any((r) => r.bundle == 'bundle' || r.bundle == 'only');
    final b = StringBuffer(_header)..writeln();
    if (hasBundle) b.writeln("import '../../services/read_bundle_hub.dart';");
    b
      ..writeln("import '../api_transport.dart';")
      ..writeln("import 'api_fns.dart';")
      ..writeln()
      ..writeln('/// 영역 $d — 서버 함수 ${list.length}.')
      ..writeln('class ${_className(d)} {')
      ..writeln('  const ${_className(d)}(this._t);')
      ..writeln('  final ApiTransport _t;');
    for (final r in list) {
      final m = r.method;
      if (!methods.add(m)) throw FormatException('영역 $d 에 같은 메서드 이름: $m');
      final viaBundle = r.bundle == 'bundle' || r.bundle == 'only';
      b
        ..writeln()
        ..writeln('  /// `${r.fn}` · ${_kindKo(r)} · ${r.timeout}초${_bundleKo(r)}');
      if (viaBundle) {
        b
          ..writeln('  Future<Map<String, dynamic>> $m([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>')
          ..writeln('      _t.call(ApiFns.${r.fn}, data, timeout: options.timeout, viaBundle: options.viaBundle);')
          ..writeln()
          ..writeln('  /// `${r.fn}` 미리 받기 항목(AlfitApi.readBundle.prefetch).')
          ..writeln('  ReadBundleItem ${m}Item([Map<String, dynamic> data = const {}]) => ReadBundleItem(ApiFns.${r.fn}.name, data);');
      } else {
        b
          ..writeln('  Future<Map<String, dynamic>> $m([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>')
          ..writeln('      _t.call(ApiFns.${r.fn}, data, timeout: options.timeout);');
      }
    }
    b.writeln('}');
    out['$kGeneratedDir/${d}_api.dart'] = b.toString();
  }

  // ── 뿌리 ──
  final root = StringBuffer(_header)
    ..writeln()
    ..writeln("import '../api_transport.dart';")
    ..writeln("import '../read_bundle_api.dart';");
  for (final d in kDomains) {
    root.writeln("import '${d}_api.dart';");
  }
  root
    ..writeln()
    ..writeln('/// 서버 호출 창구 — 화면·위젯·컨트롤러는 이것만 쓴다(httpsCallable 직접 0).')
    ..writeln('class AlfitApi {')
    ..writeln('  AlfitApi(this.transport)')
    ..writeln('      : ${kDomains.map((d) => '$d = ${_className(d)}(transport)').join(',\n        ')},')
    ..writeln('        readBundle = const ReadBundleApi();')
    ..writeln()
    ..writeln('  static final AlfitApi instance = AlfitApi(ApiTransport.instance);')
    ..writeln()
    ..writeln('  final ApiTransport transport;');
  for (final d in kDomains) {
    root.writeln('  final ${_className(d)} $d;');
  }
  root
    ..writeln('  final ReadBundleApi readBundle;')
    ..writeln('}');
  out['$kGeneratedDir/alfit_api_root.dart'] = root.toString();
  return out;
}
