part of '../firestore_service.dart';

/// [R8-P3A.1] 지원 한 건의 결과.
///
///   예전에는 bool 하나였다. 그래서 "정원이 찼다"와 "대답을 못 들었다"가
///   같은 false 로 합쳐졌고, 화면은 둘 다 "지원에 실패했습니다"라고 말했다.
///   그런데 타임아웃은 지원이 **기록된 뒤** 응답만 유실된 것일 수 있다.
///
///   그래서 세 가지를 나눈다 — 서버가 이유를 말한 것, 이미 지원돼 있던 것,
///   그리고 결과를 모르는 것.
enum ApplyOutcome {
  /// 서버가 새 지원(또는 재지원)을 기록했다.
  success,

  /// 이미 살아있는 지원이 있었다 — 사용자 입장에서는 지원된 상태다.
  alreadyApplied,

  /// 서버가 거절했다. 정원·마감·권한·서류 등 이유가 분명하다.
  failed,

  /// 기록됐는지 알 수 없다. 실패라고 단정하면 안 된다.
  unknown,

  /// [R7-PAYROLL-POLICY.4C] 보는 동안 근태·급여 처리 기준이 바뀌었다.
  ///
  ///   `failed` 와 분리한다. 정원 마감·권한·서류와 달리 **근로자가 할 일이
  ///   정해져 있다** — 바뀐 기준을 확인한 뒤 다시 지원하는 것이다.
  ///   `unknown` 과도 분리한다: 지원은 **확실히 만들어지지 않았다**.
  policyChanged,

  /// [R7-PAYROLL-POLICY.4D] 사업장에 적용할 근태·급여 기준 **자체가 없다**.
  ///
  ///   바뀐 것이 아니라 없다. 최신 기준을 다시 읽어도 해결되지 않고,
  ///   사업장이 기준을 저장해야 한다. 근로자가 할 수 있는 일이 없으므로
  ///   안내도 다르다 — 기다리는 상태다.
  policyUnavailable,
}

/// 서버의 대답을 못 들은 것으로 보는 CF 오류 코드.
///
///   명시적 도메인 코드(already-exists / failed-precondition / permission-denied
///   / invalid-argument / resource-exhausted / not-found)는 여기 들어가지 않는다.
///   그것들은 서버가 **판단해서 돌려준 답**이다.
/// [R7-PAYROLL-POLICY.4C] CF 가 실어 보낸 `details.reason` 을 읽는다.
///
///   서버 문구를 비교해 분기하지 않는다 — 문구가 바뀌면 조용히 틀린다.
///   형태를 모르면 `null` 이고, 모르는 것을 특정 이유로 단정하지 않는다.
String? _reasonOf(FirebaseFunctionsException e) {
  final d = e.details;
  if (d is Map && d['reason'] is String) return d['reason'] as String;
  return null;
}

// [R6 닫기 · J16] 결과 모름 코드는 표준 집합 하나(serverOutcomeUnknownCodes · aborted 포함)를 쓴다 — 서비스별 사본 금지.


class ApplyResult {
  const ApplyResult._(this.outcome, this.message,
      {this.code, this.applicationId, this.isReactivation = false});

  final ApplyOutcome outcome;

  /// 사용자에게 그대로 보여줘도 되는 문장.
  final String message;

  /// 분류 근거로 남기는 서버 코드(표시용 아님).
  final String? code;
  final String? applicationId;
  final bool isReactivation;

  factory ApplyResult.success({String? applicationId, bool isReactivation = false}) =>
      ApplyResult._(ApplyOutcome.success, '지원이 완료되었습니다',
          applicationId: applicationId, isReactivation: isReactivation);

  factory ApplyResult.alreadyApplied(String message) =>
      ApplyResult._(ApplyOutcome.alreadyApplied, message, code: 'already-exists');

  factory ApplyResult.failed(String message, {String? code}) =>
      ApplyResult._(ApplyOutcome.failed, message, code: code);

  factory ApplyResult.unknown(String message, {String? code}) =>
      ApplyResult._(ApplyOutcome.unknown, message, code: code);

  /// [R7-PAYROLL-POLICY.4C] 기준이 바뀌어 지원이 **만들어지지 않았다.**
  factory ApplyResult.policyChanged(String message, {String? code}) =>
      ApplyResult._(ApplyOutcome.policyChanged, message, code: code);

  /// 기준이 바뀌어 막힌 것인가 — 화면이 재확인 흐름으로 보낸다.
  bool get isPolicyChanged => outcome == ApplyOutcome.policyChanged;

  /// [R7-PAYROLL-POLICY.4D] 사업장에 기준 자체가 없어 막혔다.
  factory ApplyResult.policyUnavailable(String message, {String? code}) =>
      ApplyResult._(ApplyOutcome.policyUnavailable, message, code: code);

  bool get isPolicyUnavailable => outcome == ApplyOutcome.policyUnavailable;

  /// 지원이 canonical 하게 성립한 상태인가 — 새로 기록했든, 이미 있었든.
  bool get isApplied =>
      outcome == ApplyOutcome.success || outcome == ApplyOutcome.alreadyApplied;

  /// 이번 호출이 **새로** 기록한 것인가 (건수 집계용).
  bool get isNewlyApplied => outcome == ApplyOutcome.success;

  bool get isUnknown => outcome == ApplyOutcome.unknown;

  /// [R8-P3A.1] canonical 조회로 실제 기록됐음을 확인했을 때 결과를 정정한다.
  ApplyResult reconciledAsApplied() =>
      ApplyResult._(ApplyOutcome.success, '지원이 완료되었습니다',
          code: code, applicationId: applicationId);
}

// ═══════════════════════════════════════════════════════════
// 지원서 관리 (Application Management) — slots 구조 기반
// ═══════════════════════════════════════════════════════════

/// callableGetApplicationsByBiz 를 **끝까지** 읽는다.
///
///   [R8-P7.1] 예전에는 호출부마다 `limit: 2000` 을 넘기고 돌아온 만큼을
///   전부라고 여겼다. 서버는 cap 에서 조용히 잘랐고, 잘린 것과 그게 전부인 것을
///   구분할 방법이 없었다. 지원서가 cap 을 넘는 사업장에서는 나머지가
///   말없이 사라진다 — 관리자 화면에서는 "지원자가 없다"와 같은 모양이다.
///
///   이제 서버가 hasMore / lastDocId 를 준다. 이 함수만 거치면
///   호출부가 그 신호를 무시할 수 없다.
///
///   [maxPages] 를 다 쓰고도 더 남아 있으면 **던진다**. 조용히 자르는 것을
///   없애려는 함수가 스스로 조용히 자르면 안 된다.
Future<List<Map<String, dynamic>>> fetchApplicationsByBizPaged(
  Map<String, dynamic> params, {
  int maxPages = 50,
  Duration timeout = const Duration(seconds: 30),
}) async {

  final out = <Map<String, dynamic>>[];
  String? cursor;
  for (var page = 0; page < maxPages; page++) {
    final req = <String, dynamic>{
      ...params,
      if (cursor != null) 'startAfterDocId': cursor,
    };
    // [bundle3] 첫 쪽은 읽기 묶음이 미리 받았을 수 있다(같은 인자일 때만 · 다음 쪽은 늘 직접).
    final data = cursor == null
        ? await ReadBundleHub.instance.takeOr('callableGetApplicationsByBiz', req,
            () => AlfitApi.instance.application.getApplicationsByBiz(req, ApiCallOptions(timeout: timeout, viaBundle: false)))
        : await AlfitApi.instance.application.getApplicationsByBiz(req, ApiCallOptions(timeout: timeout, viaBundle: false));
    out.addAll((data['applications'] as List? ?? [])
        .whereType<Map>()
        .map((m) => Map<String, dynamic>.from(m)));

    // 구버전 서버는 hasMore 를 모른다 — 없으면 더 없다고 본다(기존 동작).
    if (data['hasMore'] != true) return out;
    final next = data['lastDocId'] as String?;
    if (next == null || next.isEmpty) return out;
    cursor = next;
  }
  throw StateError(
    'fetchApplicationsByBizPaged: $maxPages 페이지를 읽고도 남아 있다 '
    '(${out.length}건 로드). 조회 범위를 좁혀야 한다.',
  );
}

extension ApplicationFirestore on FirestoreService {

  /// [서버296 H3 · impl_60] uid → 마지막 내 지원 조회 응답에 `activeIncluded` 가 있었는가.
  ///   새 서버는 상한(200)으로 잘린 첫 페이지에 진행 중 관계(대기 · 초대 · 확정 · 계약 대기)를 따로 읽어 덧붙이고
  ///   그 표식으로 `activeIncluded`(덧붙인 수)를 준다. 표식이 있으면 진행 중 근무는 빠지지 않았다.
  ///   구서버는 이 키가 없다 — false(기존 방어 유지).
  static final Map<String, bool> _myApplicationsLiveComplete = {};

  /// 지원서 상한에 닿았어도 진행 중 근무는 모두 들어왔는가(새 서버 표식). 모르면 false.
  bool myApplicationsLiveComplete(String uid) => _myApplicationsLiveComplete[uid] ?? false;

  // ───────────────────────────────────────────────────────
  // 조회
  // ───────────────────────────────────────────────────────

  /// TO별 지원서 조회
  /// [statuses] 지정 시 해당 상태만 조회 (미지정 시 전체)
  /// [uid] USER 컨텍스트에서 중복 체크 시 필수 — 보안 규칙 `uid == auth.uid` 필터 충족
  ///       미전달 시 관리자 컨텍스트(businessId 필수)로 간주
  /// [slotId] 지정 시 서버에서 해당 슬롯만 거른다.
  ///   예전에는 "slotId 쿼리는 보안 규칙 제한"이라 TO 전체를 받아 클라이언트에서
  ///   걸렀다. 지금은 CF(Admin SDK) 경유라 그 제약이 없고, CF 는 이미 slotId 를
  ///   받는다. 한 슬롯을 세려고 TO 전체를 받을 이유가 없다.
  /// [R7-P1-2.2] [purpose] 는 **서버 권한 분기**를 고른다.
  ///
  ///   `applicantReview` 를 넘기면 서버가 canManageTo 를 strict 로 본다.
  ///   생략하면 지원서를 읽을 이유가 있는 네 권한 중 하나로 충분하다 —
  ///   근태·급여·계약 reader 가 같은 endpoint 를 쓰기 때문이다.
  ///   지원자 **관리** 화면은 반드시 넘긴다. 생략은 곧 우회다.
  Future<List<ApplicationModel>> getApplicationsByTOId(
    String toId, {
    String? businessId,
    String? uid,
    String? slotId,
    List<String>? statuses,
    String? purpose,
  }) async {
    assert(
      uid != null || (businessId != null && businessId.isNotEmpty),
      'getApplicationsByTOId: admin 컨텍스트에서는 businessId 필수',
    );
    // USER 컨텍스트(uid 제공): callableGetMyApplications
    // uid를 서버에서 강제 검증 — Firestore 직접 list 차단 후 CF 경유 필수
    if (uid != null && uid.isNotEmpty) {
      try {
        final result = await AlfitApi.instance.application.getMyApplications({
          'toId': toId,
          'limit': 2000,
        }, const ApiCallOptions(viaBundle: false));
        final statusSet = statuses != null ? Set<String>.from(statuses) : null;
        // slotId 는 CF 가 uid 경로에서 받지 않는다 — 여기서만 거른다.
        return (result['applications'] as List? ?? [])
            .whereType<Map>()
            .map((m) {
              final raw = _cfHydrate(Map<String, dynamic>.from(m));
              final id = raw.remove('id') as String? ?? '';
              return ApplicationModel.tryFromMap(raw, id);
            })
            .whereType<ApplicationModel>()
            .where((a) => slotId == null || a.slotId == slotId)
            .where((a) => statusSet == null || statusSet.contains(a.status))
            .toList();
      } catch (e) {
        // [R8-P7] 예전에는 여기서 빈 목록을 돌려줬다. 이 경로는 USER 의 중복지원
        //   확인에 쓰인다 — 조회가 실패했는데 "지원 내역 없음"이라고 말하면
        //   모르는 것을 없는 것으로 바꾸는 셈이다. 관리자 경로는 이미 rethrow 한다.
        debugPrint('❌ 지원자 목록 조회 실패(user): $e');
        rethrow;
      }
    }
    // 관리자 컨텍스트 — callableGetApplicationsByBiz
    try {
      final result = await fetchApplicationsByBizPaged({
        'businessId': businessId,
        'toId': toId,
        if (slotId != null && slotId.isNotEmpty) 'slotId': slotId,
        if (purpose != null) 'purpose': purpose,
        'limit': 2000,
      });
      final statusSet = statuses != null ? Set<String>.from(statuses) : null;
      final rawRows = result.whereType<Map>().toList();
      final parsed = rawRows
          .map((m) {
            final raw = _cfHydrate(Map<String, dynamic>.from(m));
            final id = raw.remove('id') as String? ?? '';
            return ApplicationModel.tryFromMap(raw, id);
          })
          .whereType<ApplicationModel>()
          .toList();
      // [DSE-CAPACITY-PROJECTION] 좌석을 **세는** 조회에서 파싱 실패는
      //   "그 사람이 없다" 가 아니라 "못 읽었다" 다.
      //
      //   capacity projection 에 파서 필수 field 가 빠져 있으면 모든 지원서가
      //   조용히 사라지고, 집계는 0 이 되어 확정된 근로자가 화면에서 없어진다.
      //   `tryFromMap` 은 null 을 돌려주고 `whereType` 이 그것을 지우므로
      //   소비자는 차이를 알 수 없었다 — 그래서 여기서 말한다.
      //   소비자들은 이미 실패를 "모름"(`statsFailed`) 또는 fail-closed 로
      //   다루므로, 던지는 쪽이 0 을 말하는 것보다 정확하다.
      if (purpose == FirestoreService.purposeCapacity &&
          parsed.length != rawRows.length) {
        throw StateError(
          '정원 조회 파싱 누락: ${rawRows.length}건 중 ${parsed.length}건만 읽음 '
          '(toId=$toId${slotId == null ? '' : ', slotId=$slotId'})',
        );
      }
      return parsed
          .where((a) => statusSet == null || statusSet.contains(a.status))
          .toList();
    } catch (e) {
      debugPrint('❌ 지원자 목록 조회 실패(admin): $e');
      rethrow; // 빈 목록 반환 시 관리자가 지원자 없는 것으로 오인
    }
  }

  /// 슬롯별 지원서 조회 (flex 타입) — callableGetApplicationsByBiz
  /// [statuses] 지정 시 해당 상태만 조회 (미지정 시 전체)
  /// [R7-P1-2.2] [purpose] — `getApplicationsByTOId` 와 같은 계약.
  Future<List<ApplicationModel>> getApplicationsBySlotId(
    String toId,
    String slotId, {
    String? businessId,
    List<String>? statuses,
    String? purpose,
  }) async {
    assert(businessId != null && businessId.isNotEmpty, 'getApplicationsBySlotId: businessId 필수');
    try {
      final result = await fetchApplicationsByBizPaged({
        'businessId': businessId ?? '',
        'toId': toId,
        'slotId': slotId,
        if (purpose != null) 'purpose': purpose,
        'limit': 2000,
      });
      final statusSet = statuses != null ? Set<String>.from(statuses) : null;
      return (result)
          .whereType<Map>()
          .map((m) {
            final raw = _cfHydrate(Map<String, dynamic>.from(m));
            final id = raw.remove('id') as String? ?? '';
            return ApplicationModel.tryFromMap(raw, id);
          })
          .whereType<ApplicationModel>()
          .where((a) => statusSet == null || statusSet.contains(a.status))
          .toList();
    } catch (e) {
      debugPrint('❌ 슬롯 지원자 목록 조회 실패: $e');
      // [R8-P7.3] 지원자 명단을 못 읽은 것을 "지원자 없음"으로 말하지 않는다

      rethrow;
    }
  }

  /// 미발송 계약서 지원서 조회 — CF 단일 호출로 CONTRACT_PENDING + 계약서 존재 여부 통합 처리.
  /// 기존 2-hop(getContractPendingByBusiness → getContractStatusBatch) 직렬 호출을 대체.
  Future<List<ApplicationModel>> getUnsentApplicationsByBusiness(
    String businessId,
  ) async {
    try {
      final result = await AlfitApi.instance.application.getUnsentApplicationsByBiz({'businessId': businessId});
      return (result['applications'] as List? ?? [])
          .whereType<Map>()
          .map((m) {
            final raw = _cfHydrate(Map<String, dynamic>.from(m));
            final id = raw.remove('id') as String? ?? '';
            return ApplicationModel.tryFromMap(raw, id);
          })
          .whereType<ApplicationModel>()
          .toList();
    } catch (e) {
      debugPrint('❌ 미발송 지원서 조회 실패: $e');
      // [R8-P7.3] 계약서를 보내야 할 건이 화면에서 사라지면 안 된다

      rethrow;
    }
  }

  /// 사업장별 전체 지원서 조회 (관리자용) — callableGetApplicationsByBiz
  Future<List<ApplicationModel>> getApplicationsByBusinessId(
    String businessId,
  ) async {
    try {
      final result = await fetchApplicationsByBizPaged({
        'businessId': businessId,
        'orderByAppliedAtDesc': true,
        // [R7-P1-2.3] 고정 인력 관리 화면이 쓴다 — canManageWorkers 도메인.
        'purpose': 'workerOperation',
        'limit': 1000,
      });
      return (result)
          .whereType<Map>()
          .map((m) {
            final raw = _cfHydrate(Map<String, dynamic>.from(m));
            final id = raw.remove('id') as String? ?? '';
            return ApplicationModel.tryFromMap(raw, id);
          })
          .whereType<ApplicationModel>()
          .toList();
    } catch (e) {
      // [R8-P7.1] 예전에는 빈 목록을 돌려줬다. 이 조회는 고정 근무자 명단의
      //   원천이다 — 실패를 "근무자 없음"으로 바꾸면 관리자가 명단이 비었다고
      //   믿는다. 실제로 이 경로는 businessId+appliedAt 복합 인덱스가 없어
      //   계속 INTERNAL 이었고, 그 사실이 빈 목록에 가려져 있었다.
      debugPrint('❌ 사업장별 지원서 조회 실패: $e');
      rethrow;
    }
  }

  /// 내 지원 내역 조회 (사용자용)
  ///
  /// 동시에 두 요청이 캐시 미스 → 둘 다 Firestore 조회 → 마지막 write가 캐시에 저장됨.
  /// Dart는 단일 스레드(isolate)이므로 await 사이에는 동시 실행이 없어
  /// 캐시 미스 감지와 Firestore 조회 사이의 race는 실질적으로 발생하지 않는다.
  /// (동일 이벤트 루프 틱 내의 동기 구간은 항상 원자적)
  /// 단, 동시 네트워크 요청이 겹치면 Firestore를 2회 조회할 수 있으나
  /// 결과는 동일하므로 last-write-wins는 안전하다 — 의도된 설계.
  /// [bundle3] 홈 묶음 등이 이미 받아 둔 내 지원 내역(신선한 캐시만 · 없으면 null) — 읽기 묶음 짐작용(조회 0).
  List<ApplicationModel>? peekMyApplications(String uid) {
    final cached = _myApplicationsCache[uid];
    final ts = _myApplicationsCacheTimestamps[uid];
    if (cached == null || ts == null ||
        DateTime.now().difference(ts) >= FirestoreService._myApplicationsCacheTTL) {
      return null;
    }
    return cached;
  }

  Future<List<ApplicationModel>> getMyApplications(String uid) async {
    // TTL 캐시 — 1분 내 동일 uid 재조회 시 캐시 반환
    final cached = _myApplicationsCache[uid];
    final ts = _myApplicationsCacheTimestamps[uid];
    if (cached != null && ts != null &&
        DateTime.now().difference(ts) < FirestoreService._myApplicationsCacheTTL) {
      return cached;
    }
    // [MY-APPS-INFLIGHT] 같은 uid 의 조회가 이미 날아가 있으면 그 응답을 함께 받는다.
    final inFlight = _myApplicationsInFlight[uid];
    if (inFlight != null) return inFlight;
    final generation = _myApplicationsGeneration[uid] ?? 0;
    final request = _fetchMyApplications(uid, cached, generation);
    _myApplicationsInFlight[uid] = request;
    void release() {
      if (identical(_myApplicationsInFlight[uid], request)) {
        _myApplicationsInFlight.remove(uid);
      }
    }
    unawaited(request.then<void>((_) => release(), onError: (Object _) => release()));
    return request;
  }

  Future<List<ApplicationModel>> _fetchMyApplications(
      String uid, List<ApplicationModel>? cached, int generation) async {
    try {
      // callableGetMyApplications — uid 서버 검증 강제
      final result = await AlfitApi.instance.application.getMyApplications({'limit': 200}, const ApiCallOptions(viaBundle: false));
      // 해석은 근로자 홈 묶음과 같은 함수(worker_home_bundle_firestore.dart) — 두 경로가 어긋나지 않게.
      final list = _parseMyApplications(result);
      _myApplicationsLiveComplete[uid] = result.containsKey('activeIncluded');
      // 출발한 뒤 무효화됐다면(지원·취소 등) 이 응답은 변경 전 값일 수 있다 — 캐시에 남기지 않는다.
      if ((_myApplicationsGeneration[uid] ?? 0) == generation) {
        _myApplicationsCache[uid] = list;
        _myApplicationsCacheTimestamps[uid] = AppClock.now();
      }
      return list;
    } catch (e) {
      // 실패를 빈 목록으로 바꾸지 않는다.
      //   빈 목록을 돌려주면 홈은 "검토중 0 · 확정 0 · 초대 0"을 자신 있게
      //   그린다 — 조회가 실패했다는 사실이 사라지고, 근로자는 자기 지원이
      //   없어진 것으로 읽는다. 호출자 전원이 try/catch를 갖고 있으므로
      //   판단은 화면이 한다. (attendance의 ...OrThrow가 같은 이유로 먼저
      //   고쳐진 것과 같은 계열이다.)
      //   캐시가 있으면 stale 데이터를 돌려주는 것이 빈 화면보다 낫다.
      debugPrint('내 지원 내역 조회 실패: $e');
      if (cached != null) return cached;
      rethrow;
    }
  }

  /// [CROSS-DOMAIN-R5.1G.1] 지원서 한 건을 **현재 상태로** 읽는다.
  ///
  /// 알림이 지목한 지원서가 첫 페이지 밖에 있을 때만 쓴다. 소유 판정은
  /// 호출부가 `uid` 비교로 한 번 더 하고(서버 규칙과 이중 방어), 여기서는
  /// 문서를 읽어 파싱만 한다. 없으면 null — 실패는 그대로 던진다
  /// ("못 읽었다"를 "없다"로 바꾸지 않는다).
  Future<ApplicationModel?> getApplicationOnce(String applicationId) async {
    final doc =
        await _firestore.collection('applications').doc(applicationId).get();
    if (!doc.exists) return null;
    return ApplicationModel.tryFromFirestore(doc);
  }

  /// 내 지원 내역 페이지네이션 조회 (내 지원 화면 전용)
  ///
  /// [startAfterDocId] cursor 문서 ID — null이면 첫 페이지
  /// 반환: {items, lastDocId, hasMore}
  /// callableGetMyApplications — uid 서버 검증 강제
  Future<Map<String, dynamic>> getMyApplicationsPaged({
    required String uid,
    int pageSize = 20,
    String? startAfterDocId,
    String? statusFilter, // null = 전체, 'active', 'inactive'
  }) async {
    try {
      Set<String>? statusSet;
      if (statusFilter == 'active') {
        statusSet = Set<String>.from(AppStatus.activeStates);
      } else if (statusFilter == 'inactive') {
        statusSet = Set<String>.from(AppStatus.inactiveStates);
      }

      final req = <String, dynamic>{
        'limit': pageSize,
        if (startAfterDocId != null) 'startAfterDocId': startAfterDocId,
        // statusFilter CF에 미전달 — 페이지네이션 커서 불일치 방지
        // CF가 statusFilter 없이 전체 목록 기준으로 커서를 설정하면
        // 클라이언트 in-memory 필터 후 페이지 크기가 줄어 마지막 페이지로 오인하는 버그
        if (statusFilter != null) 'statusFilter': statusFilter,
      };
      // [bundle3] 내 지원 첫 진입 읽기 묶음이 미리 받았으면 그 응답을 쓴다(같은 인자일 때만).
      final data = await ReadBundleHub.instance.takeOr('callableGetMyApplications', req,
          () => AlfitApi.instance.application.getMyApplications(req, const ApiCallOptions(viaBundle: false)));
      final result = (data: data);

      final items = (result.data['applications'] as List? ?? [])
          .whereType<Map>()
          .map((m) {
            final raw = _cfHydrate(Map<String, dynamic>.from(m));
            final id = raw.remove('id') as String? ?? '';
            return ApplicationModel.tryFromMap(raw, id);
          })
          .whereType<ApplicationModel>()
          .where((a) => statusSet == null || statusSet.contains(a.status))
          .toList()
        ..sort((a, b) => b.appliedAt.compareTo(a.appliedAt));

      return {
        'items': items,
        'lastDocId': result.data['lastDocId'],
        'hasMore': result.data['hasMore'] ?? false,
      };
    } catch (e) {
      // 실패를 '빈 목록 + 끝(hasMore=false)' 으로 접지 않는다 — 내 지원 화면은 던져진 실패로
      //   첫 조회 실패 본문 · 새로고침 실패 시 떠 둔 목록 유지(_stale) · 다음 페이지 실패(_moreFailed)를 이미 구분한다.
      //   예전에는 이 catch 가 그 분기를 막아 '지원 내역 없음' · 보이던 목록 덮어쓰기 · '목록 끝' 으로 보였다.
      debugPrint('지원 내역 페이지 조회 실패: $e');
      rethrow;
    }
  }

  // ───────────────────────────────────────────────────────
  // 지원하기
  // ───────────────────────────────────────────────────────

  /// [R8-P3A.1] 결과를 못 들은 지원을 canonical 상태로 되묻는다.
  ///
  ///   응답을 받지 못했다고 해서 지원이 안 된 것은 아니다. 문서 id 를
  ///   클라이언트가 계산해 맞춰보는 방식은 쓰지 않는다 — 서버는 초대·제안이
  ///   만든 기존 문서로 수렴시키거나 서버가 정한 wdId 로 id 를 만들기 때문에
  ///   클라이언트 계산과 다를 수 있다. 그래서 **관계**로 찾는다.
  ///   캐시를 쓰지도, 채우지도 않는다 — 되물을 때 옛 값을 보면 의미가 없다.
  ///   공고 범위로 좁혀 읽는 이유: 전체 목록 조회는 정렬 없이 200건 상한이라
  ///   지원이 많은 근로자에게는 방금 만든 건이 빠질 수 있다.
  Future<List<ApplicationModel>> getMyApplicationsForTOFresh(String toId) async {
    final result = await AlfitApi.instance.application.getMyApplications({
      'toId': toId,
      'limit': 200,
    }, const ApiCallOptions(viaBundle: false));
    return (result['applications'] as List? ?? [])
        .whereType<Map>()
        .map((m) {
          final raw = _cfHydrate(Map<String, dynamic>.from(m));
          final id = raw.remove('id') as String? ?? '';
          return ApplicationModel.tryFromMap(raw, id);
        })
        .whereType<ApplicationModel>()
        .toList();
  }

  /// [R8-P3A.1] 이 지원이 canonical 하게 살아 있는가.
  ///
  ///   멀티 지원 시트가 '이미 지원중'을 가려내는 기준과 같은 관계식이다.
  bool hasLandedApplication(
    List<ApplicationModel> mine, {
    required String toId,
    String? slotId,
    required String workType,
  }) {
    const live = [
      AppStatus.pending,
      AppStatus.contractPending,
      AppStatus.confirmed,
    ];
    return mine.any((app) {
      final sameSlot = (slotId == null || slotId.isEmpty)
          ? (app.slotId == null || app.slotId!.isEmpty)
          : app.slotId == slotId;
      return app.toId == toId &&
          app.selectedWorkType == workType &&
          sameSlot &&
          live.contains(app.status);
    });
  }

  /// 공고 지원 (flex: slotId 필수, contract: slotId null)
  /// callableApplyToTO — 검증+쓰기+카운터 증감 원자화
  ///   이전 이유: 클라이언트 runTransaction(검증)과 batch(쓰기) 분리로 TOCTOU 가능
  ///             서류/블랙리스트/제재/시간충돌 검증이 클라이언트에서만 이루어져 위조 가능
  /// 복합 docId: CF에서 동일하게 계산 — 동시 지원 시 트랜잭션 충돌로 하나만 성공
  Future<ApplyResult> applyToTO({
    required String toId,
    /// [R7-PAYROLL-POLICY.4C] 근로자가 **본** 근태·급여 기준의 식별 토큰.
    ///
    ///   `attendancePolicyFingerprint` 로 만든다. 서버가 commit 시점 canonical
    ///   값과 비교해, 보는 동안 사업장이 바꿨으면 거부한다. 저장되는 값의
    ///   출처가 아니다 — snapshot 은 서버가 읽은 사업장 문서에서 만든다.
    required String expectedAttendancePolicy,
    String? slotId,
    required String businessId,
    required String businessName,
    required String toTitle,
    required DateTime workDate,
    required String uid,
    required String selectedWorkType,
    String? workDetailId,
    required String startTime,
    required String endTime,
    required int wage,
    String wageType = 'hourly',
    String? workTypeIcon,
    String? workTypeColor,
    String? workTypeBackgroundColor,
    // contract 전용
    DateTime? workEndDate,
    List<String>? workDays,
    DateTime? desiredStartDate,
  }) async {
    try {
      NetworkChecker.instance.assertOnline('지원하려면 인터넷 연결이 필요합니다.');
    } on NetworkOfflineException catch (e) {
      // 보내지도 않았다 — 결과가 불확실한 경우와 구분한다.
      return ApplyResult.failed(e.message, code: 'offline');
    }
    GlobalLoadingController.show('지원 중...');
    try {
      final result = await AlfitApi.instance.application.applyToTO({
        'toId': toId,
        if (slotId != null) 'slotId': slotId,
        'businessId': businessId,
        'businessName': businessName,
        'toTitle': toTitle,
        'workDateMs': workDate.millisecondsSinceEpoch,
        'selectedWorkType': selectedWorkType,
        if (workDetailId != null && workDetailId.isNotEmpty) 'workDetailId': workDetailId,
        'startTime': startTime,
        'endTime': endTime,
        'wage': wage,
        'wageType': wageType,
        if (workTypeIcon != null) 'workTypeIcon': workTypeIcon,
        if (workTypeColor != null) 'workTypeColor': workTypeColor,
        if (workTypeBackgroundColor != null) 'workTypeBackgroundColor': workTypeBackgroundColor,
        if (workEndDate != null) 'workEndDateMs': workEndDate.millisecondsSinceEpoch,
        if (workDays != null) 'workDays': workDays,
        // [CONTRACT-PERIOD-RULE] 희망 시작일은 **달력에서 고른 날짜**다.
        //   `DateTime(y, m, d)` 의 millis 를 그대로 보내면 기기 자정이므로,
        //   UTC+13 기기에서는 서버가 KST 로 **전날**로 읽는다(그 값이 계약
        //   기간 계산의 기산일이다). 성분을 KST 달력일로 읽어 그 날의
        //   KST 자정 instant 로 보낸다 — `slot.date`·`workDate` 와 같은 꼴.
        if (desiredStartDate != null)
          'desiredStartDateMs': FormatHelper.kstMidnightOfKstDay(
                  FormatHelper.kstDayKeyOfCivil(desiredStartDate))
              .millisecondsSinceEpoch,
        'idCardConsentGiven': true, // [ID-CONSENT] 신분증 열람 사전동의 — legacy 호환 유지
        // [DOCUMENT-CONSENT] 소득신고·급여처리 목적 서류 통합 동의 — V3 신규
        // 신분증 + 급여계좌 + 통장사본을 권한 있는 관리자가 확인할 수 있음에 동의
        'documentAccessConsentGiven': true,
        // [DS-08B.5] 이 앱이 실제로 표시한 고지 문구의 버전을 함께 보낸다.
        // 서버는 이 값을 기록한다 — 배포 시점의 최신 버전을 쓰지 않는다.
        // 따라서 Functions가 앱보다 먼저 배포돼도 동의 의미가 바뀌지 않는다.
        'documentAccessConsentVersion': DocumentAccessConsent.version,
        // [R7-PAYROLL-POLICY.4C] 내가 본 기준 — stale 탐지 입력이다.
        'expectedAttendancePolicy': expectedAttendancePolicy,
      });
      final data = result;
      final isReactivation = data['isReactivation'] as bool? ?? false;

      clearCache(toId: toId);
      invalidateMyApplicationsCache(uid);
      // newApplication 알림은 callableApplyToTO CF 내부에서 Admin SDK로 발송됨 (클라이언트 불필요)
      debugPrint('✅ ${isReactivation ? "재지원" : "지원"} 완료: $toTitle / $selectedWorkType');
      return ApplyResult.success(
        applicationId: data['applicationId'] as String?,
        isReactivation: isReactivation,
      );
    } on FirebaseFunctionsException catch (e) {
      // [R8-P3A.1] 서버가 이유를 말해준 것과, 대답 자체를 못 들은 것은 다르다.
      //
      //   서버는 지원을 커밋한 뒤 관리자 알림을 보낸다. 그 알림은 try/catch 로
      //   감싸여 있어 실패해도 success 를 돌려준다 — 여기까지는 안전하다.
      //   문제는 **대답이 오지 않는 경우**다. 타임아웃·연결 끊김이면 지원은
      //   이미 기록됐을 수 있는데 클라이언트는 알 길이 없다.
      //   그걸 "지원 실패"라고 말하면 사실이 아닌 말을 하는 것이다.
      debugPrint('❌ 지원 CF 오류: ${e.code} / ${e.message}');
      // [12-06] 서버 문구는 공통 거르기를 거친다 — 앞 사유 코드 꼬리표(NATIONALITY_UNCONFIRMED …)는 떼고, 개발 문장((wdId=…))은 보이지 않는다.
      final msg = userFacingServerMessage(e.message) ?? '지원하지 못했어요 · 공고 상태와 지원 조건을 확인해 주세요';
      if (serverOutcomeUnknownCodes.contains(e.code)) {
        return ApplyResult.unknown(
            '지원 결과를 확인하지 못했어요.', code: e.code);
      }
      if (e.code == ApiCode.alreadyExists) {
        return ApplyResult.alreadyApplied(msg);
      }
      // [.55] 새 약관 미동의로 거절 — 서버 메시지 앞의 내부 코드를 보이지 않고, 홈 약관 카드가
      //   서버 판정을 다시 읽게 한다(홈을 연 채 시행 시각이 지나 카드가 숨어 있던 경우).
      if ((e.message ?? '').startsWith('LEGAL_RECONSENT_REQUIRED')) {
        LegalReadinessSignal.bump();
        return ApplyResult.failed('변경된 약관에 동의한 뒤 지원할 수 있어요. 홈의 약관 안내에서 확인해 주세요.',
            code: 'LEGAL_RECONSENT_REQUIRED');
      }
      // [R7-PAYROLL-POLICY.4C] 기준 변경은 실패와 다른 상태다 — 근로자가 할
      //   일이 정해져 있고, 지원은 **확실히 만들어지지 않았다**.
      //   `details.reason` 으로 판정한다(문구 비교가 아니다).
      final reason = _reasonOf(e);
      // [R7-PAYROLL-POLICY.4D] 기준이 **없는** 것과 **바뀐** 것을 합치지
      //   않는다 — 근로자가 할 일이 다르다(기다린다 vs 다시 확인한다).
      if (reason == 'ATTENDANCE_POLICY_UNAVAILABLE') {
        return ApplyResult.policyUnavailable(msg, code: reason);
      }
      if (reason == 'ATTENDANCE_POLICY_CHANGED' ||
          reason == 'ATTENDANCE_POLICY_NOT_DISCLOSED') {
        return ApplyResult.policyChanged(msg, code: reason);
      }
      return ApplyResult.failed(msg, code: e.code);
    } on TimeoutException catch (e) {
      debugPrint('❌ 지원 타임아웃: $e');
      return ApplyResult.unknown('지원 결과를 확인하지 못했어요.', code: 'timeout');
    } catch (e) {
      // 정체를 모르는 실패다. 보냈는지조차 단정할 수 없으므로 실패로 못 박지 않는다.
      debugPrint('❌ 지원 실패: $e');
      return ApplyResult.unknown('지원 결과를 확인하지 못했어요.', code: 'unknown');
    } finally {
      GlobalLoadingController.hide();
    }
  }

  // ───────────────────────────────────────────────────────
  // 상태 변경
  // ───────────────────────────────────────────────────────

  /// 지원서 거절 — callableRejectApplication CF 호출
  /// rejectedBy는 CF에서 callerUid로 서버 강제 (클라이언트 위조 불가)
  /// statusHistory.at도 CF 서버 타임스탬프로 기록
  Future<void> rejectApplication(String applicationId, {String? message}) async {
    NetworkChecker.instance.assertOnline('거절 처리를 하려면 인터넷 연결이 필요합니다.');
    try {
      await ApiTransport.instance.callRaw(ApiFns.callableRejectApplication, {
        'applicationId': applicationId,
        if (message != null) 'message': message,
      });
    } on FirebaseFunctionsException {
      rethrow;
    } catch (e) {
      debugPrint('❌ [Application] 거절 실패: $e');
      rethrow;
    }
  }

  // ───────────────────────────────────────────────────────
  // 충돌 체크
  // ───────────────────────────────────────────────────────

  /// 특정 날짜 × 사업장의 단기 PENDING 지원자 조회 (지원명단용)
  /// callableGetApplicationsByBiz (workDateGteMs/LtMs)
  /// [R7-P1-2.2] [purpose] — 지원자 **검토** 목록이다. 호출부(당일 명단)는
  ///   `applicantReview` 를 넘겨 서버가 canManageTo 를 보게 한다.
  ///   [STATUS-DIALOG-READS.27] [reviewRaw] — `applicantReview` 로 읽은 그날 원본을 이미
  ///   요청 중이면 그것을 함께 쓴다(초대 현황과 같은 요청). 다른 purpose 에는 주지 않는다.
  Future<List<ApplicationModel>> getPendingApplicationsByDateAndBusiness({
    required DateTime date,
    required String businessId,
    String? purpose,
    Future<List<Map<String, dynamic>>>? reviewRaw,
  }) async {
    assert(reviewRaw == null || purpose == FirestoreService.purposeApplicantReview);
    // [R1.2.1] KST 영업일 창. canonical workDate가 KST 자정 instant이므로
    //   기기 local 자정으로 창을 만들면 UTC 기기에서 그 지원자가 창 밖으로 나간다.
    final (dateStart, dateEnd) = FormatHelper.kstDayRange(date);
    try {
      final result = await (reviewRaw ?? fetchApplicationsByBizPaged({
        'businessId': businessId,
        'workDateGteMs': dateStart.millisecondsSinceEpoch,
        'workDateLtMs': dateEnd.millisecondsSinceEpoch,
        if (purpose != null) 'purpose': purpose,
        'limit': 2000,
      }));
      return (result)
          .whereType<Map>()
          .map((m) {
            final raw = _cfHydrate(Map<String, dynamic>.from(m));
            final id = raw.remove('id') as String? ?? '';
            return ApplicationModel.tryFromMap(raw, id);
          })
          .whereType<ApplicationModel>()
          .where((app) => app.status == AppStatus.pending && !app.isLongTermApplication)
          .toList();
    } catch (e) {
      debugPrint('❌ 지원자 조회 실패: $e');
      // [R8-P7.3] 그날 대기 중인 지원자를 못 읽은 것을 "대기 없음"으로 말하지 않는다

      rethrow;
    }
  }

  /// 특정 월 × 사업장의 단기 PENDING 지원서 목록 조회 (승인대기 캘린더용)
  Future<List<ApplicationModel>> getPendingApplicationsByMonthAndBusiness({
    required DateTime month,
    required String businessId,
  }) async {
    // [R1.2.1] KST 영업월 — 기기 local 1일 자정을 쓰면 UTC 기기에서 창이
    //   9시간 밀려 KST 1일 근무가 빠지고 다음 달 1일이 끼어든다.
    final (monthStart, monthEnd) = FormatHelper.kstMonthRange(month);
    try {
      final result = await fetchApplicationsByBizPaged({
        'businessId': businessId,
        'workDateGteMs': monthStart.millisecondsSinceEpoch,
        'workDateLtMs': monthEnd.millisecondsSinceEpoch,
        // [R7-P1-2.3] 대기 지원자 월별 조회 — 검토 목적이다.
        'purpose': 'applicantReview',
        'limit': 2000,
      });
      return (result)
          .whereType<Map>()
          .map((m) {
            final raw = _cfHydrate(Map<String, dynamic>.from(m));
            final id = raw.remove('id') as String? ?? '';
            return ApplicationModel.tryFromMap(raw, id);
          })
          .whereType<ApplicationModel>()
          .where((app) => app.status == AppStatus.pending && !app.isLongTermApplication)
          .toList();
    } catch (e) {
      // [R1.2.1] ERROR != ZERO. 빈 목록으로 삼키면 조회 실패가 '승인 대기 0건'이
      //   되어 관리자가 처리할 일이 없다고 믿게 된다. 호출자(캘린더)가 ERROR 상태를
      //   그린다. 유일한 호출자이므로 다른 화면에 영향 없다.
      debugPrint('❌ [승인대기] 월별 조회 실패: $e');
      rethrow;
    }
  }

  /// [SYSTEM-INTEGRATION-R2.2] 그 영업일의 **초대 현황** — 지원과 섞지 않는다.
  ///
  /// `PENDING`은 지원자가 관심을 표시한 것이고 `INVITED`는 관리자가 먼저 제안한
  /// 것이다. 사람 수를 합쳐 `대기 N명`으로 보여주면 관리자는 자기가 보낸 초대가
  /// 몇 건 떠 있는지, 더 보내야 하는지를 알 수 없다.
  ///
  /// 반환 대상:
  ///   · `INVITED`            아직 응답하지 않은 초대
  ///   · 초대에서 갈라진 종료 상태 (`REJECTED`/`CANCELED`/`AUTO_CANCELED`/`EXPIRED`)
  ///     — `invitedAt`이 있는 문서만. 초대로 시작하지 않은 거절·취소는 제외한다.
  ///
  /// 확정(`CONFIRMED`/`CONTRACT_PENDING`)은 이미 확정 명단이 담당하므로
  /// 여기서 중복해 싣지 않는다.
  ///
  /// ERROR != ZERO: 실패는 throw. 호출부가 `초대 현황을 확인하지 못했어요`를
  /// 그린다 — 조회 실패를 `초대 중 0명`으로 바꾸지 않는다.
  /// [STATUS-DIALOG-READS.27] 그날 × 사업장의 지원 검토(`applicantReview`) 원본.
  ///   대기 지원자와 초대 현황은 **같은 요청**(같은 창·같은 purpose·같은 limit)을 따로 보냈다.
  ///   소비자는 각 행을 `Map.from` 으로 복사한 뒤 고치므로 한 응답을 함께 써도 서로 섞이지 않는다.
  Future<List<Map<String, dynamic>>> fetchDayApplicantReviewRaw({
    required DateTime date,
    required String businessId,
  }) {
    // [bundle7] 인자는 [dayApplicantReviewParams] 한 곳에서 만든다(업무별 현황 첫 진입 읽기 묶음과 같은 맵).
    return fetchApplicationsByBizPaged(dayApplicantReviewParams(date: date, businessId: businessId));
  }

  /// [bundle7] 그날 × 사업장 지원 검토 첫 쪽 인자 — [fetchDayApplicantReviewRaw] 와 읽기 묶음 미리 받기가 같은 맵을 쓴다.
  static Map<String, dynamic> dayApplicantReviewParams({required DateTime date, required String businessId}) {
    final (dateStart, dateEnd) = FormatHelper.kstDayRange(date);
    return {
      'businessId': businessId,
      'workDateGteMs': dateStart.millisecondsSinceEpoch,
      'workDateLtMs': dateEnd.millisecondsSinceEpoch,
      'limit': 2000,
      'purpose': FirestoreService.purposeApplicantReview,
    };
  }

  Future<List<ApplicationModel>> getDayInvitationsByDateAndBusiness({
    required DateTime date,
    required String businessId,
    Future<List<Map<String, dynamic>>>? reviewRaw,
  }) async {
    final result =
        await (reviewRaw ?? fetchDayApplicantReviewRaw(date: date, businessId: businessId));
    return (result)
        .whereType<Map>()
        .map((m) {
          final raw = _cfHydrate(Map<String, dynamic>.from(m));
          final id = raw.remove('id') as String? ?? '';
          return ApplicationModel.tryFromMap(raw, id);
        })
        .whereType<ApplicationModel>()
        // 초대로 시작한 문서만 — invitedAt은 callableInviteWorker만 기록한다.
        .where((a) => a.invitedAt != null)
        .where((a) =>
            a.status == AppStatus.invited ||
            a.status == AppStatus.expired ||
            a.status == AppStatus.rejected ||
            a.status == AppStatus.canceled ||
            a.status == AppStatus.autoCanceled)
        .toList();
  }

  /// 연장/종료 **결정이 남아 있을 수 있는** 장기 근무자 조회.
  ///
  /// [CORRECTION-EXPIRED-UNDECIDED-RENEWAL-ACTION-SURFACE]
  ///   예전에는 `workEndDate >= fromDate` 로만 읽었다. 종료일이 지난
  ///   미결정 건은 애초에 조회되지 않아, 화면 필터를 고쳐도 나타날 수
  ///   없었다. 이제 지난 쪽으로도 읽는다.
  ///
  ///   최종 판정은 호출자가 `needsRenewalDecision` 으로 한다 —
  ///   이 함수는 후보를 모으는 일만 한다.
  ///
  /// [BLOCKER-RENEWAL-DECISION-QUEUE-POPULATION-PARITY]
  ///   그 뒤에도 하한 하나가 남아 있었다. `lookBack = 180일`.
  ///   Home 의 서버 집계는 하한이 없어서, 종료 후 181일이 지난 미결정
  ///   건을 Home 은 세고 이 조회는 못 찾았다. 같은 사람을 두고
  ///   **Home 1건 · 목적지 0건**이 될 수 있었다.
  ///
  ///   하한을 키우지 않고 없앤다. 180을 365로 바꾸는 것은 같은 결함을
  ///   미래로 미루는 것이고, 제품 규칙에 "180일 지나면 결정이 끝난다"
  ///   같은 것은 없다. 결정 queue 에서 빠지는 근거는 domain state 다.
  ///
  ///   대신 **상한**(`workEndDate < today + 16일`)을 추가한다. 예전에는
  ///   상한이 없어 먼 미래 계약까지 읽었다 — 서버 집계와 같은 창으로
  ///   맞추면서 읽는 양은 오히려 줄어든다.
  ///
  ///   status 는 두 번의 질의로 나눠 서버에서 좁힌다. 이 callable 은
  ///   `status ==` 하나만 받으므로 CONFIRMED · CONTRACT_PENDING 을
  ///   각각 읽어 합친다(semantic union). 기존 복합 인덱스
  ///   `(businessId, status, workEndDate)` 를 그대로 쓰고, 단기 지원서·
  ///   취소 건을 읽지 않는다.
  Future<List<ApplicationModel>> getExpiringLongTermApplications({
    required String businessId,
    required DateTime fromDate,
  }) async {
    try {
      final endBeforeMs =
          renewalCandidateEndBefore(fromDate).millisecondsSinceEpoch;

      // 두 status 를 각각 읽는다. 실패하면 던진다 — 한쪽만 읽고
      // "그게 전부"라고 말하지 않는다.
      final pages = await Future.wait(
        kRenewalDecisionStatuses.map(
          (status) => fetchApplicationsByBizPaged({
            'businessId': businessId,
            'status': status,
            'workEndDateLtMs': endBeforeMs,
            // [R7-P1-2.3] 계약 만료·갱신 — canManageContract 도메인.
            'purpose': 'contractReview',
            'limit': 200,
          }),
        ),
      );

      final byId = <String, ApplicationModel>{};
      for (final raw in pages.expand((p) => p)) {
        final map = _cfHydrate(Map<String, dynamic>.from(raw));
        final id = map.remove('id') as String? ?? '';
        final app = ApplicationModel.tryFromMap(map, id);
        if (app == null) continue;
        if (!app.isLongTermApplication) continue;
        if (app.isTerminationApproved) continue;
        byId[app.id] = app;
      }
      return byId.values.toList();
    } catch (e) {
      debugPrint('❌ [계약확인필요] 조회 실패: $e');
      // [R8-P7.3] 계약 결정이 남은 건을 못 읽은 것을 "없음"으로 말하지 않는다

      rethrow;
    }
  }

  // [R6 J14] 실패를 [] 로 접던 관대 변형 getConfirmedWorkersByDateAndBusiness 는 지웠다(앱 호출 0 · 모든 호출부가
  //   [getConfirmedWorkersByDateAndBusinessOrThrow] 를 쓴다 — 못 읽음 ≠ 근무자 없음).

  /// [AH-V2-06] 확정 근무자 조회 — 실패를 throw로 전파한다.
  ///
  /// 관리자 Home처럼 이 목록으로 사람 수를 세는 곳은 조회 실패가 0명으로
  /// 보이면 안 된다 (ERROR != ZERO). 파싱 단계의 per-doc 방어는 그대로 두고,
  /// 네트워크·권한 실패만 밖으로 내보낸다.
  ///
  /// callableGetApplicationsByBiz (workDateGteMs/LtMs, workEndDateGteMs)
  Future<List<ApplicationModel>> getConfirmedWorkersByDateAndBusinessOrThrow({
    required DateTime date,
    required String businessId,
  }) async {
    // [R1.2.1] 대기 지원자 쿼리와 같은 KST 영업일 창을 쓴다 —
    //   두 목록이 같은 다이얼로그에 나란히 서므로 경계가 어긋나면 안 된다.
    {
      // [R7-P1-2.3] 확정 근무자 명단 — Home·당일 명단·근무 운영이 공유한다.
      //   canManageWorkers 도메인이다. 여기에 canManageTo 를 요구하면
      //   근무 운영만 맡은 관리자가 자기 화면을 잃는다.
      // [bundle3] 인자는 [confirmedWorkersParams] 한 곳에서 만든다(읽기 묶음 미리 받기와 같은 맵).
      final p = confirmedWorkersParams(date: date, businessId: businessId);
      //   purpose 는 호출부에도 그대로 적는다(목적 경계 계약 ALP — 같은 값이라 인자 맵은 그대로).
      final futures = await Future.wait([
        fetchApplicationsByBizPaged({...p[0], 'purpose': 'workerOperation'}),
        fetchApplicationsByBizPaged({...p[1], 'purpose': 'workerOperation'}),
      ]);

      // [BUNDLE1] 해석·거름은 관리자 홈 묶음과 같은 함수(confirmedWorkersFromRaw).
      return confirmedWorkersFromRaw(date: date, shortRaw: futures[0], longRaw: futures[1]);
    }
  }

  /// [bundle3] 확정 근무자 명단 두 조회의 인자(단기 workDate 창 · 장기 workEndDate ≥ D) — 개별 조회와 읽기 묶음이 같은 맵을 쓴다.
  static List<Map<String, dynamic>> confirmedWorkersParams({required DateTime date, required String businessId}) {
    final (dateStart, dateEnd) = FormatHelper.kstDayRange(date);
    return [
      {
        'businessId': businessId,
        'workDateGteMs': dateStart.millisecondsSinceEpoch,
        'workDateLtMs': dateEnd.millisecondsSinceEpoch,
        'purpose': 'workerOperation',
        'limit': 2000,
      },
      {
        'businessId': businessId,
        'workEndDateGteMs': dateStart.millisecondsSinceEpoch,
        'purpose': 'workerOperation',
        'limit': 2000,
      },
    ];
  }

  /// [bundle3] 근무 달력 marker 두 조회의 인자 — [getSeatedWorkDatesInRange] 와 읽기 묶음이 같은 맵을 쓴다.
  static List<Map<String, dynamic>> seatedRangeParams(
      {required DateTime start, required DateTime end, required String businessId}) {
    final (rangeStart, _) = FormatHelper.kstDayRange(start);
    final (_, rangeEnd) = FormatHelper.kstDayRange(end);
    return [
      {
        'businessId': businessId,
        'workDateGteMs': rangeStart.millisecondsSinceEpoch,
        'workDateLtMs': rangeEnd.millisecondsSinceEpoch,
        'purpose': 'workerOperation',
        'limit': 2000,
      },
      {
        'businessId': businessId,
        'workEndDateGteMs': rangeStart.millisecondsSinceEpoch,
        'purpose': 'workerOperation',
        'limit': 2000,
      },
    ];
  }

  /// [BUNDLE1] 확정 근무자 명단 — 두 조회(단기 workDate 창 · 장기 workEndDate ≥ D)의 **원자료**에서 만든다.
  ///   개별 경로(위)와 관리자 홈 묶음(callableGetAdminHomeBundle roster 섹션)이 같은 함수를 쓴다.
  static List<ApplicationModel> confirmedWorkersFromRaw({
    required DateTime date,
    required List<dynamic> shortRaw,
    required List<dynamic> longRaw,
  }) {
    final (dateStart, _) = FormatHelper.kstDayRange(date);
    {
      List<ApplicationModel> parseApps(List<dynamic> r) =>
          (r)
              .whereType<Map>()
              .map((m) {
                final raw = _cfHydrate(Map<String, dynamic>.from(m));
                final id = raw.remove('id') as String? ?? '';
                return ApplicationModel.tryFromMap(raw, id);
              })
              .whereType<ApplicationModel>()
              .toList();

      final results = [parseApps(shortRaw), parseApps(longRaw)];

      // 단기 쿼리 결과에 type 필터가 없어 장기 지원서(type=long_term)가
      // workDate == 오늘인 경우 shortTermApps에도 포함될 수 있는 중복 버그 수정.
      // isLongTermApplication getter로 클라이언트 필터링하여 단기만 남긴다.
      const confirmedStatuses = {AppStatus.confirmed, AppStatus.contractPending};
      final shortTermApps = results[0]
          .where((app) => confirmedStatuses.contains(app.status) && !app.isLongTermApplication)
          .toList();

      final longTermCandidates = results[1]
          .where((app) => confirmedStatuses.contains(app.status) && app.workDays != null && app.workDays!.isNotEmpty)
          .toList();

      final result = <ApplicationModel>[...shortTermApps];

      final dayWeekday = FormatHelper.weekday(date);

      for (final app in longTermCandidates) {
        if (isLongTermSeatedOnDate(app, dateStart, dayWeekday)) result.add(app);
      }

      return result;
    }
  }

  /// 장기 지원서가 [dayStart]에 실제 운영 대상인지 — 단일 판정.
  ///
  /// [PREDEVICE-WORK-CALENDAR] 근무 탭의 "그 날 일하는 사람" 규칙은 원래 당일
  /// 명단 조회 안에 인라인으로 있었다. 달력 marker가 같은 날짜에 대해 다른 답을
  /// 내면 marker와 목록이 서로 다른 현실이 되므로, 규칙을 한 곳으로 꺼내
  /// 당일 조회와 범위 조회가 같은 함수를 부르게 한다.
  ///
  /// 우선순위는 isWorkingOnDate getter와 같다: extra → leave → workDays.
  ///
  /// [dayStart]는 KST 영업일의 시작(kstDayRange의 첫 값),
  /// [dayWeekday]는 그 날짜의 요일 문자열이다.
  static bool isLongTermSeatedOnDate(
    ApplicationModel app,
    DateTime dayStart,
    String dayWeekday,
  ) {
    if (app.workDays == null || app.workDays!.isEmpty) return false;

    final endDate = app.actualResignDate ?? app.workEndDate;
    if (endDate == null) return false;

    // [R6 J27 D13] 입력은 모두 시각(저장 DATE_ONLY · 확정 시각 · KST 영업일 시작) — 같은 KST 근무일 키로 비교한다.
    //   (옛 식은 dayStart 의 UTC 성분과 저장일의 기기 local 성분을 섞어 KST 기기에서도 추가·휴무일이 하루 어긋났다.)
    final day = Kst.dayOf(dayStart);
    var startOnly = Kst.dayOf(app.desiredStartDate ?? app.workDate);
    if (app.confirmedAt != null && app.desiredStartDate == null) {
      final confirmedDay = Kst.dayOf(app.confirmedAt!);
      if (confirmedDay.isAfter(Kst.dayOf(app.workDate))) startOnly = confirmedDay;
    }
    final endOnly = Kst.dayOf(endDate);
    if (day.isBefore(startOnly) || day.isAfter(endOnly)) return false;

    // extraWorkDates 우선 — 비정규 요일 추가 근무일이면
    // workDays에 그 요일이 없어도 포함되어야 한다.
    final isExtraWork = app.extraWorkDates != null && app.extraWorkDates!.any((d) => Kst.dayOf(d) == day);
    if (isExtraWork) return true;

    if (app.leaveDates != null && app.leaveDates!.isNotEmpty) {
      final isLeave = app.leaveDates!.any((d) => Kst.dayOf(d) == day);
      if (isLeave) return false;
    }

    return app.workDays!.contains(dayWeekday);
  }

  /// [start, end) 사이에서 운영 대상 근무자가 한 명이라도 있는 KST 날짜 집합.
  ///
  /// [PREDEVICE-WORK-CALENDAR] 달력 marker 전용 조회.
  ///
  ///   날짜마다 쿼리를 돌리지 않는다 — 사업장당 두 번(단기 범위 · 장기 후보)만
  ///   읽고, 판정은 당일 명단과 **같은 규칙**으로 메모리에서 한다. 보이는 달이
  ///   31일이든 42칸이든 읽기 횟수는 그대로다.
  ///
  ///   실패는 삼키지 않는다. marker가 없는 것과 못 불러온 것은 다르고,
  ///   dot이 하나도 없는 달력은 "그 달에 일이 없다"로 읽힌다.
  ///
  /// 반환값은 KST 자정 기준 DateTime 집합(FormatHelper.toKstDate와 같은 포맷).
  Future<Set<DateTime>> getSeatedWorkDatesInRange({
    required DateTime start,
    required DateTime end,
    required String businessId,
  }) async {
    final (rangeStart, _) = FormatHelper.kstDayRange(start);
    final (_, rangeEnd) = FormatHelper.kstDayRange(end);

    // [bundle3] 인자는 [seatedRangeParams] 한 곳에서 만든다 — 단기: 보이는 범위 전체 · 장기: 범위 시작 이후 종료되는
    //   계약 후보(당일 조회와 같은 조건) · [R7-P1-2.3] 근무 달력 — canManageWorkers 도메인.
    final p = seatedRangeParams(start: start, end: end, businessId: businessId);
    final futures = await Future.wait([
      fetchApplicationsByBizPaged({...p[0], 'purpose': 'workerOperation'}),
      fetchApplicationsByBizPaged({...p[1], 'purpose': 'workerOperation'}),
    ]);

    List<ApplicationModel> parseApps(List<Map<String, dynamic>> r) =>
        (r)
            .whereType<Map>()
            .map((m) {
              final raw = _cfHydrate(Map<String, dynamic>.from(m));
              final id = raw.remove('id') as String? ?? '';
              return ApplicationModel.tryFromMap(raw, id);
            })
            .whereType<ApplicationModel>()
            .toList();

    final parsed = futures.map(parseApps).toList();
    const confirmedStatuses = {AppStatus.confirmed, AppStatus.contractPending};

    final dates = <DateTime>{};

    // 단기 — 지원서의 근무일 하나가 곧 그 날짜다.
    for (final app in parsed[0]) {
      if (!confirmedStatuses.contains(app.status)) continue;
      if (app.isLongTermApplication) continue;
      dates.add(FormatHelper.toKstDate(app.workDate));
    }

    // 장기 — 범위의 각 날짜에 당일 명단과 같은 규칙을 적용한다.
    final longTerm = parsed[1]
        .where((app) =>
            confirmedStatuses.contains(app.status) &&
            app.workDays != null &&
            app.workDays!.isNotEmpty)
        .toList();
    if (longTerm.isNotEmpty) {
      for (var d = rangeStart;
          d.isBefore(rangeEnd);
          d = d.add(const Duration(days: 1))) {
        final key = FormatHelper.toKstDate(d);
        if (dates.contains(key)) continue; // 이미 단기로 잡힌 날
        final weekday = FormatHelper.weekday(d);
        for (final app in longTerm) {
          if (isLongTermSeatedOnDate(app, d, weekday)) {
            dates.add(key);
            break;
          }
        }
      }
    }

    return dates;
  }

  Future<List<ApplicationModel>> getConfirmedSchedules({
    required String uid,
    required DateTime workDate,
  }) async {
    // TTL 캐시 — 날짜별 3분 캐시 (지원 상태 변경 시 invalidateMyApplicationsCache로 무효화)
    final dateStr = '${workDate.year}-${workDate.month.toString().padLeft(2, '0')}-${workDate.day.toString().padLeft(2, '0')}';
    final cacheKey = '${uid}_$dateStr';
    final cached = _confirmedSchedulesCache[cacheKey];
    final cachedTs = _confirmedSchedulesCacheTs[cacheKey];
    if (cached != null && cachedTs != null &&
        DateTime.now().difference(cachedTs) < FirestoreService._confirmedSchedulesCacheTTL) {
      return cached;
    }

    try {
      // 단기/장기 분리 병렬 조회로 전환 — 기존 limit:2000 단일 조회 대비 데이터 전송량 90%↓
      // 단기: isLongTerm=false 서버 필터 + 클라이언트 날짜 필터 (limit:200)
      // 장기: isLongTerm=true 서버 필터 + 클라이언트 스케줄 필터 (limit:50)

      final results = await Future.wait([
        AlfitApi.instance.application.getMyApplications({
          'statuses': AppStatus.confirmedStatuses,
          'isLongTerm': false,
          'limit': 200,
        }, const ApiCallOptions(viaBundle: false)),
        AlfitApi.instance.application.getMyApplications({
          'statuses': AppStatus.confirmedStatuses,
          'isLongTerm': true,
          'limit': 50,
        }, const ApiCallOptions(viaBundle: false)),
      ]);

      ApplicationModel? parseApp(Map m) {
        final raw = _cfHydrate(Map<String, dynamic>.from(m));
        final id = raw.remove('id') as String? ?? '';
        return ApplicationModel.tryFromMap(raw, id);
      }

      final shortTermAll = (results[0]['applications'] as List? ?? [])
          .whereType<Map>().map(parseApp).whereType<ApplicationModel>().toList();
      final longTermAll = (results[1]['applications'] as List? ?? [])
          .whereType<Map>().map(parseApp).whereType<ApplicationModel>().toList();

      // [R6-B J27 · A6-D13] 같은 근무일 = KST 근무일 키가 같다(저장 시각 → Kst.dayOf · 기기 시간대 무관).
      final dateKey = FormatHelper.toKstDate(workDate);

      final shortTerm = shortTermAll.where((a) => FormatHelper.toKstDate(a.workDate) == dateKey).toList();

      final longTermCandidates = longTermAll
          .where((a) => a.isWorkingOnDate(workDate))
          .toList();

      final combined = [...shortTerm, ...longTermCandidates];
      _confirmedSchedulesCache[cacheKey] = combined;
      _confirmedSchedulesCacheTs[cacheKey] = AppClock.now();
      return combined;
    } catch (e) {
      // [R6 J14] 못 읽은 것을 '확정 일정 없음'(또는 기한 지난 캐시)으로 돌려주지 않는다 — 던져서
      //   지원 대화상자가 '내 일정 확인 불가 · 다시 시도'를 말한다(겹침 판정의 권위는 서버 그대로).
      debugPrint('❌ 확정 일정 조회 실패: $e');
      rethrow;
    }
  }

}
