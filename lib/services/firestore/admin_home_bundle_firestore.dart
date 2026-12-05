part of '../firestore_service.dart';

// ═══════════════════════════════════════════════════════════
// [BUNDLE1 · 2026-12-02] 관리자 홈 묶음 — callableGetAdminHomeBundle 앱 쪽
// ═══════════════════════════════════════════════════════════
//
//   관리자 홈 첫 화면이 따로 부르던 callable 7종과 클라이언트 Firestore 직접 읽기(사업장 · 공고 준비 · 근무시간 ·
//   공고 목록 flex 슬롯)를 **한 번의 호출**로 받는다(콜드 노출 함수 N → 1 · 앱 시작 직후 Firestore 첫 연결 대기 제거).
//
//   · 홈이 회차를 연다(`begin`) — 그 순간 묶음 하나를 출발시킨다. 홈의 각 loader 는 **원래 읽기 경계 그대로** 부르고,
//     경계(AdminHomeReads.of · getTOGroupItemsLight · loadFlexSlots)가 회차의 섹션을 한 번씩 꺼내 쓴다(`takeOr`).
//     그래서 화면의 병합·파생·판정 코드는 바뀌지 않는다 — 바뀐 것은 원자료가 어디서 오는가뿐이다.
//   · 섹션 의미 = 기존 개별 호출과 같다. 성공 섹션은 같은 해석 함수로 같은 모델이 되고, 실패 섹션은 그 섹션만 실패다
//     (FirebaseFunctionsException · 같은 code — 빈 목록/0 합성 0).
//   · 회차가 없거나 · 요청하지 않은 섹션이거나 · 인자가 회차와 다르거나 · 이미 꺼냈거나 · 도착 뒤 [_freshFor] 가 지났으면
//     **원래 개별 경로**로 간다(늦게 다시 부르는 loader 가 낡은 값을 받지 않게).
//   · 묶음 전체 실패: 구서버(not-found/unimplemented)면 이 프로세스에서 묶음을 끄고, 그 밖이면 이번 회차만 —
//     둘 다 각 loader 가 원래 개별 경로로 다시 읽는다(첫 화면이 묶음 오류 하나로 통째로 비지 않게).
//   · uid · generation echo 가 다르면 응답 전체를 버린다(다른 계정/옛 회차의 늦은 응답).
//
// [F318 · 감사318 §5 · F317-SESSION 과 같은 규칙] 회차는 출발 때 uid + 세션 세대([SessionEpoch])에 묶인다.
//   · 응답 도착: 세션이 바뀌었으면(로그아웃 · 계정 전환 · 같은 계정 새 세션) 응답을 버린다.
//   · 꺼낼 때: 세션이 바뀌었으면 회차를 버리고 원래 개별 경로(지금 세션의 호출).
//   · 기다림이 끝날 때: 세션이 바뀌었으면 [ReadBundleSessionChanged](새 계정으로 대신 부르지 않는다 — 옛 loader 재생 0) ·
//     회차가 닫혔으면([end] · 홈 dispose) 미리 받은 값을 쓰지 않고 원래 개별 경로(같은 세션).
//   · 세션 세대가 오르는 순간 남은 회차를 동기로 버린다.

/// 관리자 홈 회차 요청 — 홈이 지금 그릴 범위 그대로.
class AdminHomeRoundRequest {
  const AdminHomeRoundRequest({
    required this.uid,
    required this.day,
    required this.businessIds,
    required this.sections,
    this.selectedBusinessId,
    this.postingScopeIds,
  });

  final String uid;

  /// 근무일 D(KST 날짜).
  final DateTime day;

  /// 홈 사업장 목록(소유자 = 관리 사업장 · 하위 관리자 = 선택 사업장).
  final List<String> businessIds;

  /// 서버 섹션 이름(summary · staffing · businesses · units · attendance · readiness · adminTOs · legalReadiness).
  final Set<String> sections;

  /// 요약·인력 조회 범위(하위 관리자만 · 소유자는 null) — 개별 호출이 보내던 값 그대로.
  final String? selectedBusinessId;

  /// 공고 목록 범위(WorkforceController 와 같은 값). null 이면 공고 섹션을 묻지 않는다.
  final List<String>? postingScopeIds;
}

class AdminHomeRound {
  AdminHomeRound(this.req, this.dayStartMs, this.dayEndMs, this.future, {this.sessionEpoch = 0});
  final AdminHomeRoundRequest req;
  final int dayStartMs;
  final int dayEndMs;
  final Future<Map<String, dynamic>?> future;

  /// [F318] 출발 때의 세션 세대.
  final int sessionEpoch;

  /// [F318] 회차가 닫혔다([AdminHomeBundleHub.end] · 세션 변경) — 기다리던 소비는 미리 받은 값을 쓰지 않는다.
  bool ended = false;
  DateTime? arrivedAt;
  final Set<String> taken = <String>{};
}

class AdminHomeBundleHub {
  AdminHomeBundleHub._() {
    // [F318] 세션 세대가 오르는 순간(로그아웃 시작 · 계정 전환) 남은 회차를 동기로 버린다.
    SessionEpoch.addListener(_onSessionChanged);
  }
  static final AdminHomeBundleHub instance = AdminHomeBundleHub._();

  /// 도착 뒤 이 시간이 지나면 회차를 쓰지 않는다(늦게 출발한 재조회는 새로 읽는다).
  static const Duration _freshFor = Duration(seconds: 15);

  bool _unsupported = false;
  AdminHomeRound? _round;
  int _gen = 0;

  /// 시험용 호출 대역(null = 실제 callable).
  @visibleForTesting
  Future<Map<String, dynamic>> Function(Map<String, dynamic> payload)? debugCall;

  /// [F318] 시험용 인증 uid 대역(null = FirebaseAuth).
  @visibleForTesting
  String? Function()? debugUid;

  @visibleForTesting
  void debugReset() {
    _unsupported = false;
    _round = null;
    debugCall = null;
    debugUid = null;
  }

  @visibleForTesting
  bool get debugHasRound => _round != null;

  void _onSessionChanged() {
    _round?.ended = true;
    _round = null;
  }

  /// 지금 인증 uid. [known] = 확인할 수 있었는가(Firebase 미초기화 시험 환경이면 false — 세션 세대만 본다).
  ({bool known, String? uid}) _authUid() {
    final f = debugUid;
    if (f != null) return (known: true, uid: f());
    try {
      return (known: true, uid: FirebaseAuth.instance.currentUser?.uid);
    } catch (_) {
      return (known: false, uid: null);
    }
  }

  /// [F318] 회차가 출발한 세션이 아직 지금 세션인가(세션 세대 · uid).
  bool _sessionAlive(AdminHomeRound r) {
    if (r.sessionEpoch != SessionEpoch.current) return false;
    final a = _authUid();
    return !a.known || a.uid == r.req.uid;
  }

  @visibleForTesting
  bool get debugUnsupported => _unsupported;

  /// 회차를 연다 — 묶음 하나를 바로 출발시킨다. 이전 회차는 버린다.
  void begin(AdminHomeRoundRequest req) {
    if (_unsupported) {
      _round = null;
      return;
    }
    // [F318] 출발 세션에 묶는다 — 요청 uid 가 지금 인증 uid 와 다르면 회차를 열지 않는다(각 loader 는 원래 개별 경로).
    final sessionEpoch = SessionEpoch.current;
    final auth = _authUid();
    if (auth.known && auth.uid != req.uid) {
      _round?.ended = true;
      _round = null;
      return;
    }
    final (start, end) = FormatHelper.kstDayRange(req.day);
    final generation = '${req.uid}#${++_gen}';
    final payload = <String, dynamic>{
      'generation': generation,
      'sections': req.sections.toList(),
      'businessIds': req.businessIds.toSet().toList(),
      if (req.selectedBusinessId != null) 'selectedBusinessId': req.selectedBusinessId,
      if (req.postingScopeIds != null) 'adminTOsBusinessIds': req.postingScopeIds,
      'dayStartMs': start.millisecondsSinceEpoch,
      'dayEndMs': end.millisecondsSinceEpoch,
    };
    late final AdminHomeRound round;
    final future = PerfLog.timed('PERF_HOME.call', 'adminHomeBundle', () => _invoke(payload),
            count: (Map<String, dynamic> d) => (d['sections'] as Map?)?.length ?? 0)
        .then<Map<String, dynamic>?>((data) {
      round.arrivedAt = AppClock.now();
      if (data['version'] != 1 || data['uid'] != req.uid || '${data['generation']}' != generation ||
          !_sessionAlive(round)) {
        debugPrint('⚠️ [관리자 홈 묶음] 다른 계정/옛 회차/옛 세션 응답 — 버리고 개별 경로');
        return null;
      }
      final s = data['sections'];
      return s is Map ? Map<String, dynamic>.from(s) : null;
    }, onError: (Object e) {
      round.arrivedAt = AppClock.now();
      if (e is FirebaseFunctionsException && (e.code == ApiCode.notFound || e.code == ApiCode.unimplemented)) {
        _unsupported = true;
        debugPrint('ℹ️ [관리자 홈 묶음] 서버에 묶음 함수가 없다 — 이 실행에서는 개별 호출(1회 기록)');
      } else {
        debugPrint('⚠️ [관리자 홈 묶음] 전체 실패 — 이번 회차는 개별 호출로: $e');
      }
      return null;
    });
    round = AdminHomeRound(req, start.millisecondsSinceEpoch, end.millisecondsSinceEpoch, future,
        sessionEpoch: sessionEpoch);
    _round = round;
  }

  /// 회차를 닫는다(홈 dispose) — 남은 섹션을 다른 화면이 꺼내 쓰지 않게.
  ///   [F318] 이미 꺼내 기다리던 소비도 닫힌 회차의 값을 쓰지 않는다(원래 개별 경로).
  void end() {
    _round?.ended = true;
    _round = null;
  }

  Future<Map<String, dynamic>> _invoke(Map<String, dynamic> payload) async {
    final fake = debugCall;
    if (fake != null) return fake(payload);
    // [J17] 명세 창구(callRaw) — 세션이 바뀐 늦은 응답은 ReadBundleSessionChanged(캐시 주입 0 · 표시 0). 회차 검사는 호출부 그대로.
    return ApiTransport.asMap(ApiFns.callableGetAdminHomeBundle, await ApiTransport.instance.callRaw(
        ApiFns.callableGetAdminHomeBundle, payload, timeout: const Duration(seconds: 60)));
  }

  /// 회차의 섹션 하나를 꺼낸다. 쓸 수 없으면 [direct](원래 개별 경로).
  ///   [path] = sections 안의 위치(예: ['perBusiness', bizId, 'units']). 마지막 칸이 {ok, data|code} 섹션이다.
  ///   [rawList] 이면 마지막 칸이 섹션 표식 없는 원자료(flex 슬롯)다 — 있으면 성공, 없으면 [direct].
  Future<T> takeOr<T>(
    String key, {
    required List<String> path,
    required bool Function(AdminHomeRound r) matches,
    required FutureOr<T> Function(Object? data) parse,
    required Future<T> Function() direct,
    bool directOnSectionError = false,
    bool rawList = false,
  }) {
    final r = _round;
    if (r == null) return direct();
    // [F318] 꺼낼 때 — 다른 세션의 회차면 버리고 지금 세션의 원래 호출.
    if (r.ended || !_sessionAlive(r)) {
      if (identical(_round, r)) _round = null;
      return direct();
    }
    final arrived = r.arrivedAt;
    if (arrived != null && AppClock.now().difference(arrived) > _freshFor) return direct();
    if (r.taken.contains(key) || !matches(r)) return direct();
    r.taken.add(key);
    return r.future.then<T>((sections) {
      // [F318] 기다림이 끝날 때 — 세션이 바뀌었으면 끝(새 계정으로 대신 부르지 않는다) · 닫힌 회차면 원래 호출.
      if (!_sessionAlive(r)) throw ReadBundleSessionChanged('adminHomeBundle:$key');
      if (r.ended) return direct();
      if (sections == null) return direct();
      Object? node = sections;
      for (final p in path) {
        node = node is Map ? node[p] : null;
      }
      if (rawList) {
        return node is List ? parse(node) : direct();
      }
      if (node is! Map) return direct(); // 요청하지 않은 섹션
      if (node['ok'] == true) return parse(node['data']);
      if (directOnSectionError) return direct();
      throw FirebaseFunctionsException(
        code: '${node['code'] ?? 'unknown'}',
        message: node['message'] as String? ?? 'adminHomeBundle:$key',
      );
    });
  }

  // ── 매칭 도우미 ──
  static bool sameIds(List<String>? a, List<String>? b) {
    if (a == null || b == null) return false;
    final x = a.toSet().toList();
    final y = b.toSet().toList();
    if (x.length != y.length) return false;
    for (var i = 0; i < x.length; i++) {
      if (x[i] != y[i]) return false;
    }
    return true;
  }

  static bool hasSection(AdminHomeRound r, String s) => r.req.sections.contains(s);
  static bool hasBiz(AdminHomeRound r, String bizId) => r.req.businessIds.contains(bizId);
  static int dayStartOf(DateTime date) => FormatHelper.kstDayRange(date).$1.millisecondsSinceEpoch;
}

// ── 해석 — 개별 호출과 **같은 함수**(개별 경로도 이 함수를 쓴다) ──────────────────────

/// callableGetAdminAttendances 응답 items → 근태(개별 경로 `_callableGetAdminAttendancesWithLimit` 와 같은 해석).
List<AttendanceModel> parseAdminAttendanceItems(List<dynamic>? items) => (items ?? const [])
    .whereType<Map>()
    .map((e) {
      final m = Map<String, dynamic>.from(e);
      final id = m.remove('id') as String? ?? '';
      return AttendanceModel.tryFromMap(m, id);
    })
    .whereType<AttendanceModel>()
    .toList();

/// callableGetDayStaffingDetail 응답 → 회차(개별 경로 `getDayStaffingDetail` 와 같은 해석).
List<DayStaffingRow> parseDayStaffingRows(Object? data) =>
    ((data is Map ? data['rows'] : null) as List? ?? [])
        .map(DayStaffingRow.tryFromMap)
        .whereType<DayStaffingRow>()
        .toList();

/// 묶음 사업장 원자료 → 사업장(개별 경로의 사업장 일괄 조회처럼 손상 문서만 건너뛴다 · 실패는 섹션 오류로 던진다).
List<BusinessModel> parseBundleBusinesses(Object? data) {
  final list = (data is Map ? data['businesses'] : null) as List? ?? const [];
  return list.whereType<Map>().map((m) {
    final raw = _cfHydrate(Map<String, dynamic>.from(m));
    final id = raw.remove('id') as String? ?? '';
    try {
      return BusinessModel.fromMap(raw, id);
    } catch (e) {
      debugPrint('⚠️ BusinessModel 파싱 실패 [$id]: $e');
      return null;
    }
  }).whereType<BusinessModel>().toList();
}

/// 묶음 flex 슬롯 원자료 → (id, data) 목록(Timestamp 복원 — Firestore 직접 읽기와 같은 값).
List<({String id, Map<String, dynamic> data})> parseBundleSlotDocs(Object? data) =>
    (data as List).whereType<Map>().map((m) {
      final raw = _cfHydrate(Map<String, dynamic>.from(m));
      final id = raw.remove('id') as String? ?? '';
      return (id: id, data: raw);
    }).toList();

/// 묶음 근무시간 원자료(서버 `srvAhbWorkDetailRaw`) → [WorkDetailRawSource] 의 조회표.
({Map<String, List<dynamic>?> slots, Map<String, List<dynamic>?> tos, Set<String> slotMissing, Set<String> toMissing})
    parseBundleWorkDetailRaw(Object? data) {
  final m = data is Map ? data : const {};
  final slots = <String, List<dynamic>?>{};
  final tos = <String, List<dynamic>?>{};
  final slotMissing = <String>{};
  final toMissing = <String>{};
  void fill(Object? src, Map<String, List<dynamic>?> out, Set<String> missing) {
    if (src is! Map) return;
    src.forEach((k, v) {
      final key = '$k';
      if (v == null) {
        missing.add(key);
      } else if (v is Map) {
        final wd = v['wd'];
        out[key] = wd is List ? wd.map((e) => e is Map ? Map<String, dynamic>.from(e) : e).toList() : null;
      }
    });
  }
  fill(m['slots'], slots, slotMissing);
  fill(m['tos'], tos, toMissing);
  return (slots: slots, tos: tos, slotMissing: slotMissing, toMissing: toMissing);
}
