// lib/services/payroll_payment_service.dart
//
// 급여 지급(송금) 관리 서비스
// - 단건/일괄 이체 완료 처리
// - 지급방식 변경 요청 CRUD
// - 중간정산 요청 CRUD
// - CSV 내보내기 데이터 생성
//
// 비용 최적화:
//   - 이체 처리는 WriteBatch (최대 500건 분할)
//   - 목록 조회는 pageSize=30 기본
//   - 상태 필터는 서버사이드 where()

import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../models/core/attendance_model.dart';
import '../models/core/payment_change_request_model.dart';
import '../models/core/interim_settlement_request_model.dart';
import '../utils/format_helper.dart';
import '../utils/payroll_due_scope.dart';
import '../utils/server_reject_codes.dart';
import 'read_bundle_hub.dart';
import '../time/time.dart';
import '../api/alfit_api.dart';

/// 미이체 조회를 끝까지 하지 못했다 — "0건"도 "N건"도 아니다.
class PayrollQueryIncomplete implements Exception {
  const PayrollQueryIncomplete(this.reason, {this.unreadable = const []});
  final String reason;

  /// 읽지 못한 급여 기록 — 근태 문서 id 와 오류 **유형**만.
  ///   값·이름·계좌는 담지 않는다. 재시도로 풀리지 않는 데이터 오류를 찾는 재료다.
  final List<({String id, String type})> unreadable;

  /// 관리자에게 보일 짧은 참조 코드(문제 기록 id 들의 해시 앞 6자) — 지원 요청 시 로그와 맞춘다.
  String? get reference {
    if (unreadable.isEmpty) return null;
    final ids = unreadable.map((u) => u.id).toList()..sort();
    return sha256.convert(utf8.encode(ids.join(','))).toString().substring(0, 6);
  }

  @override
  String toString() => 'PayrollQueryIncomplete: $reason'
      '${unreadable.isEmpty ? '' : ' ref=$reference unreadable=${unreadable.length}'}';
}

// CF 응답에서 {_seconds, _nanoseconds} 맵을 Timestamp로 재수화
Map<String, dynamic> _cfHydrate(Map<String, dynamic> m) {
  return m.map((k, v) {
    if (v is Map) {
      final vm = Map<String, dynamic>.from(v);
      if (vm.containsKey('_seconds')) {
        try {
          return MapEntry(k, Timestamp(
            (vm['_seconds'] as num).toInt(),
            (vm['_nanoseconds'] as num? ?? 0).toInt(),
          ));
        } catch (_) {}
      }
      return MapEntry(k, _cfHydrate(vm));
    } else if (v is List) {
      return MapEntry(k, v.map((e) =>
        e is Map ? _cfHydrate(Map<String, dynamic>.from(e)) : e
      ).toList());
    }
    return MapEntry(k, v);
  });
}

/// 커서 기반 페이지네이션 결과
class PayrollPage<T> {
  final List<T> records;
  /// 다음 페이지 시작 커서 — null이면 마지막 페이지
  final DocumentSnapshot? cursor;
  final bool hasMore;

  PayrollPage({required this.records, this.cursor, required this.hasMore});
}

class PayrollPaymentService {
  static final PayrollPaymentService _instance =
      PayrollPaymentService._internal();
  factory PayrollPaymentService() => _instance;
  PayrollPaymentService._internal();

  /// [PERF-A1.F] 급여 근태 **읽기** 한 번을 기다리는 최대 시간.
  ///
  ///   `HttpsCallableOptions(timeout:)` 은 연결이 성립하지 않는 동안에는 적용되지
  ///   않았다 — 서버에 닿지 못하면 기기 TCP 재시도가 끝날 때까지 기다렸다
  ///   (LOCAL 실측 135초, .38 84초). 같은 30초를 화면 쪽에서도 지킨다.
  ///   기다리기만 멈춘다 — 늦게 온 응답은 버려지고 화면은 오류·다시 시도를 보인다.
  ///   읽기 전용이다. 쓰기(이체·정산)에는 쓰지 않는다 — 결과 불명을 실패로 단정하지 않는다.
  static const readWait = Duration(seconds: 30);

  /// [bundle3] 급여 탭 첫 진입 읽기 묶음이 같은 인자로 미리 받았으면 그 응답을 쓴다(나머지는 원래 호출).
  Future<({Map<String, dynamic> data})> _readAttendances(
          Map<String, dynamic> data) =>
      ReadBundleHub.instance
          .takeOr('callableGetAdminAttendances', data,
              () => AlfitApi.instance.attendance.getAdminAttendances(
                  data, const ApiCallOptions(timeout: readWait, viaBundle: false)))
          .then((d) => (data: d))
          .timeout(readWait);

  /// [bundle3] 미이체 전체 조회의 '지금' — 읽기 묶음이 첫 쪽 인자를 만든 순간을 15초 동안 한 번만 빌려 쓴다
  ///   (같은 구간 경계 = 같은 인자 → 미리 받은 응답을 그대로 쓴다). 없거나 지났으면 지금 시각.
  static final Map<String, DateTime> _outstandingAnchors = {};

  static List<(DateTime, DateTime)> _outstandingRanges(DateTime now) {
    final farPast = Kst.midnightOf(2020, 1, 1); // [R6 J27 D4] 시작 = KST 2020-01-01 00:00(기기 시간대 무관)
    final tomorrow = now.add(const Duration(days: 1));
    // 730일 = CF TWO_YEARS_MS(2*365*24*60*60*1000ms)와 정확히 일치.
    // 서버 조건이 > 이므로 730일 == TWO_YEARS_MS는 통과.
    const chunkDuration = Duration(days: 730);
    final ranges = <(DateTime, DateTime)>[];
    DateTime chunkStart = farPast;
    while (chunkStart.isBefore(tomorrow)) {
      DateTime chunkEnd = chunkStart.add(chunkDuration);
      if (chunkEnd.isAfter(tomorrow)) {
        chunkEnd = tomorrow;
      }
      ranges.add((chunkStart, chunkEnd));
      chunkStart = chunkEnd; // half-open: next start = previous end
    }
    return ranges;
  }

  /// [bundle3] 급여 탭 첫 진입 읽기 묶음 — 미이체 전체 조회([getAllOutstandingWages])의 구간별 **첫 쪽** 인자.
  static List<Map<String, dynamic>> outstandingFirstPageParams(String businessId) {
    final now = AppClock.now();
    _outstandingAnchors[businessId] = now;
    return [
      for (final r in _outstandingRanges(now))
        {
          'businessId': businessId,
          'startMs': r.$1.millisecondsSinceEpoch,
          'endMs': r.$2.millisecondsSinceEpoch,
          'wageStatus': AttendanceModel.wageConfirmed,
        },
    ];
  }

  // ══════════════════════════════════════════════════════════
  // 송금 처리 (이체 완료 처리) — CF callableMarkTransferredBatch 경유
  // confirmed→transferred 법적 상태 전이: Trust Boundary Charter 기준 CF 필수
  // ══════════════════════════════════════════════════════════

  /// 단건 이체 완료 처리 — callableMarkTransferredBatch(attendanceIds 1건) 위임
  ///
  /// [SIM-XFER-COUNT] 서버가 말한 결과(이번에 바꾼 건수·이미 이체된 건)를 돌려준다.
  ///   제외는 여전히 [TransferBlockedException] 으로 올라온다.
  Future<MarkTransferResult> markTransferred({
    required String attendanceId,
    required String businessId,
    String? transferNote,
    // 알림 발송용 — null이면 CF에서 알림 생략
    String? workerUserId,
    String? workerName,
    String? businessName,
    int? finalWage,
    String? applicationId,
  }) async {
    // 이름은 알림 문구의 장식일 뿐 수신자·대상이 아니다.
    //   이름을 모르면 알림을 빼지 않고 이름 칸만 뺀다 — 화면 대체 문구('이름 확인 불가')나
    //   uid 를 사람 이름처럼 서버로 보내지 않는다. 문구는 서버가 이름 유무로 고른다.
    final name = workerName?.trim();
    final notifications = (workerUserId != null &&
            businessName != null &&
            finalWage != null)
        ? [
            {
              'userId': workerUserId,
              if (name != null && name.isNotEmpty) 'workerName': name,
              'businessName': businessName,
              'businessId': businessId,
              'finalWage': finalWage,
              'attendanceId': attendanceId,
              if (applicationId != null && applicationId.isNotEmpty)
                'applicationId': applicationId,
            }
          ]
        : null;

    final raw = await ApiTransport.instance.callRaw(ApiFns.callableMarkTransferredBatch, {
      'businessId': businessId,
      'attendanceIds': [attendanceId],
      if (transferNote != null && transferNote.isNotEmpty) 'transferNote': transferNote,
      if (notifications != null) 'notifications': notifications,
    });
    // [PII-DOC-R0.2] 단건 경로도 제외를 **성공으로 읽지 않는다.**
    //
    //   예전에는 여기서 lockedBySettlement만 봤다. 그래서 다른 이유로
    //   제외된 건은 아무것도 바뀌지 않았는데 화면이 "1건 이체 완료 처리되었습니다"를
    //   띄웠다. legacy를 fail-close하는 순간 이 침묵은 곧바로 거짓말이 된다.
    final data = raw as Map<dynamic, dynamic>? ?? {};
    final skipped = (data['skipped'] as List?)?.cast<String>() ?? [];
    final already = (data['alreadyTransferred'] as List?)?.cast<String>() ?? [];
    final blocked = (data['blocked'] as Map?) ?? {};

    final processed = (data['processed'] as int?) ?? 0;
    final outcome = MarkTransferResult(
      bankSkipped: const [],
      settlementLocked: const [],
      transferredNow: processed,
      alreadyTransferred: already,
    );
    if (already.contains(attendanceId)) return outcome; // 멱등 — 이미 이체됨
    if (!skipped.contains(attendanceId)) return outcome; // 정상 처리

    final reason = blocked[attendanceId];
    throw TransferBlockedException(
      attendanceId: attendanceId,
      code: reason is String ? reason : null,
    );
  }

  /// 일괄 이체 완료 처리 — callableMarkTransferredBatch(최대 200건/청크) 위임
  // 재시도 시: 이미 transferred된 건은 CF에서 멱등 처리(processed++ 후 skip)
  // [impl_32 · 2026-11-27] 알림은 **청크마다 그 청크 근태의 것만** 싣는다.
  //   예전에는 전체 알림을 첫 청크(성공할 때까지)에만 실었다. 서버는 ① 알림 200개 초과를 거래 전에 거절하고
  //   ② 알림을 그 호출에서 실제 처리한 attendanceId 로만 거른다(index.ts callableMarkTransferredBatch).
  //   그래서 200건 넘게 고르면 모든 청크가 거절돼 이체 0건이 됐고, 둘째 청크 이후 근태의 알림은 걸러져 발송 0이었다.
  //   이제 각 청크가 자기 근태의 알림(≤ 200)만 보내고, 서버가 그 청크에서 처리한 건만 발송한다 — 문구·수신자·필드 그대로.
  /// [반환값] CF 처리 결과 — skip 원인 구분 포함
  Future<MarkTransferResult> markTransferredBatch({
    required List<String> attendanceIds,
    required String businessId,
    String? transferNote,
    List<TransferNotificationInfo>? notificationInfos,
  }) async {
    Map<String, Object> toPayload(TransferNotificationInfo n) => {
              'userId': n.workerUserId,
              // 모르는 이름은 보내지 않는다(단건 경로와 같은 규칙).
              if (n.workerName != null && n.workerName!.trim().isNotEmpty)
                'workerName': n.workerName!.trim(),
              'businessName': n.businessName,
              'businessId': n.businessId,
              'finalWage': n.finalWage,
              'attendanceId': n.attendanceId,
              if (n.applicationId != null && n.applicationId!.isNotEmpty)
                'applicationId': n.applicationId!,
            };

    final List<String> chunkErrors = [];
    Object? firstChunkError; // [impl_59] 화면 안내용 — 첫 실패 예외(코드로 안내를 고른다 · 문자열을 띄우지 않는다)
    final List<String> allSkipped = [];             // 전체 skip attendanceId
    final List<String> allLockedBySettlement = [];  // ISR lock으로 skip된 ID
    // 이미 이체돼 있던 건 — 새로 처리한 것이 아니다.
    final List<String> allAlreadyTransferred = [];
    // [PII-DOC-R0.2] attendanceId → 제외 사유 토큰
    final Map<String, String> allBlocked = {};
    // 서버 성공 응답을 받은 청크의 처리 건수 누적
    // 실패 청크는 0건으로 처리 (클라이언트에서 추정 불가)
    int confirmedCount = 0;
    for (int i = 0; i < attendanceIds.length; i += 200) {
      final chunk = attendanceIds.skip(i).take(200).toList();
      // [impl_32] 이 청크 근태의 알림만 — 실패한 청크의 알림은 어디에도 실리지 않는다(허위 이체 완료 알림 0 · 예전 [FIX] 의 뜻 유지).
      //   빈 목록이면 키 자체를 보내지 않는다(0건 알림 0 — 예전과 같다).
      final chunkNotifs = notificationInfos == null
          ? const <Map<String, Object>>[]
          : notificationsForChunk(notificationInfos, chunk).map(toPayload).toList();
      try {
        final raw = await ApiTransport.instance.callRaw(ApiFns.callableMarkTransferredBatch, {
          'businessId': businessId,
          'attendanceIds': chunk,
          if (transferNote != null && transferNote.isNotEmpty) 'transferNote': transferNote,
          if (chunkNotifs.isNotEmpty) 'notifications': chunkNotifs,
        });
        // CF 응답에서 skip 원인 구분 수집
        final data = raw as Map<dynamic, dynamic>? ?? {};
        final skipped = (data['skipped'] as List?)?.cast<String>() ?? [];
        final locked = (data['lockedBySettlement'] as List?)?.cast<String>() ?? [];
        allSkipped.addAll(skipped);
        allLockedBySettlement.addAll(locked);
        // [PII-DOC-R0.2] 사유를 그대로 옮긴다 — 화면에서 다시 추측하지 않도록.
        final blocked = (data['blocked'] as Map?) ?? {};
        blocked.forEach((k, v) {
          if (k is String && v is String) allBlocked[k] = v;
        });
        // 서버가 실제로 바꾼 건수를 그대로 쓴다.
        //   예전에는 chunk 크기에서 skip을 뺐는데, 이미 이체돼 있던 건은
        //   skip도 아니어서 새로 처리한 것처럼 세어졌다. 같은 목록을 다시
        //   보내도 늘 "N건 처리"로 보이던 이유다.
        confirmedCount += (data['processed'] as int?) ?? 0;
        allAlreadyTransferred
            .addAll((data['alreadyTransferred'] as List?)?.cast<String>() ?? []);
      } catch (e) {
        final msg = e is FirebaseFunctionsException
            ? (e.message ?? e.code)
            : e.toString();
        debugPrint('⚠️ [markTransferredBatch] 청크 ${i ~/ 200 + 1} 실패: $msg');
        chunkErrors.add('청크 ${i ~/ 200 + 1}: $msg');
        firstChunkError ??= e;
      }
    }
    if (chunkErrors.isNotEmpty) {
      // 부분 성공 정보를 포함한 예외로 throw
      // confirmedCount > 0이면 이전 청크가 성공 완료됨 — caller가 구분하여 표시
      throw PartialBatchException(
        confirmedProcessedCount: confirmedCount,
        chunkErrors: chunkErrors,
        firstError: firstChunkError,
      );
    }
    // bank skip = allSkipped에서 locked 제외
    final bankSkipped = allSkipped.where((id) => !allLockedBySettlement.contains(id)).toList();
    return MarkTransferResult(
      bankSkipped: bankSkipped,
      settlementLocked: allLockedBySettlement,
      transferredNow: confirmedCount,
      alreadyTransferred: allAlreadyTransferred,
      blockedReasons: allBlocked,
    );
  }

  /// [impl_32] 청크 [chunk] 의 근태에 해당하는 알림만(입력 순서 유지 · 같은 근태 알림이 여럿이면 첫 하나 — 중복 발송 0).
  @visibleForTesting
  static List<TransferNotificationInfo> notificationsForChunk(
      List<TransferNotificationInfo> infos, List<String> chunk) {
    final want = chunk.toSet();
    final seen = <String>{};
    return [
      for (final n in infos)
        if (want.contains(n.attendanceId) && seen.add(n.attendanceId)) n,
    ];
  }

  /// 이체 취소 — transferred → confirmed (CF callableCancelTransfer 경유)
  /// firestore.rules 클라이언트 직접 역전환 전면 차단 → Admin SDK CF 경유만 가능
  Future<void> cancelTransfer({
    required String attendanceId,
    required String businessId,
    required String cancelNote,
  }) async {
    await ApiTransport.instance.callRaw(ApiFns.callableCancelTransfer, {
      'attendanceId': attendanceId,
      'businessId': businessId,
      'cancelNote': cancelNote,
    });
  }

  // ══════════════════════════════════════════════════════════
  // 급여 지급 현황 조회
  // ══════════════════════════════════════════════════════════

  /// 특정 사업장 + 월의 확정/이체 출근기록 조회 (커서 페이지네이션)
  /// - [cursor]: 직전 페이지의 마지막 문서 (최초 조회 시 null)
  /// - [pageSize]: 페이지당 레코드 수 (기본 200)
  /// - 반환된 [PayrollPage.hasMore]=true 이면 cursor를 넘겨 다음 페이지 조회 가능
  ///
  /// [직접 Firestore 유지 — 의도적 결정]
  /// startAfterDocument(cursor)는 DocumentSnapshot을 커서로 사용하므로
  /// CF 반환값(직렬화된 Map)으로 커서를 재구성할 수 없어 CF 이전 불가.
  /// 단, businessId isEqualTo 단일 등호필터는 request.query.filters.businessId를
  /// callableGetAdminAttendances (startMs/endMs + wageStatus)
  /// cursor 기반 페이지네이션은 CF에서 미지원 → pageSize 단위 전체 조회 후 클라이언트 슬라이싱
  Future<PayrollPage<AttendanceModel>> getPayrollRecords({
    required String businessId,
    required int year,
    required int month,
    String? wageStatus,
    int pageSize = 200,
    DocumentSnapshot? cursor,  // CF 이전 후 미사용 (하위 호환 유지)
    // [W1 12-07] 읽을 반열린 시각 구간 `[start, end)` — 없으면 달력 월. 주급 보기는 달을 걸치는 주차까지
    //   읽으려고 `PayslipPeriodHelper.weeklyFetchRangeOf` 를 넘긴다(최대 37일 · 서버 상한 2년 안).
    ({DateTime start, DateTime end})? range,
  }) async {
    try {
      // [R6 J27 D4] KST 달 반열린 구간 [1일 00:00, 다음 달 1일 00:00) — 기기 시간대 무관.
      final monthRange = range ?? Kst.monthRangeOf(year, month);
      final monthStart = monthRange.start;
      final monthEnd   = monthRange.end;

      final result = await _readAttendances({
        'businessId': businessId,
        'startMs': monthStart.millisecondsSinceEpoch,
        'endMs': monthEnd.millisecondsSinceEpoch,
        if (wageStatus != null) 'wageStatus': wageStatus,
      });

      final rawItems = (result.data['items'] as List? ?? []);
      final allRecords = rawItems.whereType<Map>().map((m) {
        final raw = _cfHydrate(Map<String, dynamic>.from(m));
        final id = raw.remove('id') as String? ?? '';
        return AttendanceModel.tryFromMap(raw, id);
      }).whereType<AttendanceModel>().toList();

      // CF는 전체 레코드 반환 — cursor 기반 슬라이싱 제거
      // 이전 버그: cursor!=null에서도 첫 페이지 재반환 → load more 시 중복 데이터 누적
      return PayrollPage(records: allRecords, hasMore: false);
    } catch (e) {
      debugPrint('❌ 급여 현황 조회 실패: $e');
      rethrow; // 0건 반환 시 관리자가 급여 없는 것으로 오인 → 에러 전파
    }
  }

  // ══════════════════════════════════════════════════════════
  // 오늘 처리할 송금 조회
  // ══════════════════════════════════════════════════════════

  /// 오늘(KST)까지 지급 예정인 미이체 건수 (급여 탭 배너)
  ///
  /// [PAYROLL-BANNER-DUE-SCOPE] 배너를 누르면 여는 목록(전체 미이체 + 오늘까지 지급
  ///   예정)과 **같은 조회·같은 조건**으로 센다. 예전에는 기기 로컬 23:59:59 를 기준으로
  ///   서버에 따로 물었고(`paymentDueDateLteMs`), 0원 노쇼도 걸러내지 않았다.
  Future<int?> getTodayPaymentCount({
    required String businessId,
    DateTime? referenceDate,
  }) async {
    // 실패 = null(미조회) — 0 이면 지급 건 없는 것으로 오인한다.
    final r = await ApiResult.guard(() => getAllOutstandingWages(businessId: businessId));
    return r.when(
      ok: (records) => PayrollDueScope.dueByToday(records, referenceDate ?? PayrollDueScope.now()).length,
      failure: (e) {
        debugPrint('❌ 오늘 지급 건수 조회 실패: $e');
        return null;
      },
    );
  }

  /// 전체 미이체 근태 기록 조회 (홈 "급여 미이체" Action 진입용)
  /// 월 필터 없이 wageStatus=confirmed 전체 조회
  /// 기간: 2020-01-01 ~ 내일 (충분히 넓은 범위, 실제 미이체는 수개월 이내)
  /// CF TWO_YEARS_MS(730일) 제한 준수: 단일 oversized request →
  ///            730일 단위 sequential chunk + merge. calendar-year +2 금지.
  ///            half-open [start, end): next_start = previous_end → gap/duplicate 없음.
  Future<List<AttendanceModel>> getAllOutstandingWages({
    required String businessId,
  }) async {
    try {
      // [PAYROLL-ALL-UNTRANSFERRED] 구간 경계는 예전과 같다 — 먼저 전부 정한다([_outstandingRanges] 한 곳).
      // [bundle3] 읽기 묶음이 방금(15초 안) 같은 사업장 첫 쪽 인자를 만들었으면 그 '지금'을 한 번 쓴다.
      final anchor = _outstandingAnchors.remove(businessId);
      final now = (anchor != null && DateTime.now().difference(anchor) < const Duration(seconds: 15))
          ? anchor
          : AppClock.now();
      final ranges = _outstandingRanges(now);

      // 구간끼리는 서로의 결과를 쓰지 않는다(사업장·구간·급여상태만 입력, 서버는
      //   workDate >= start AND < end). 그래서 함께 보낸다 — 예전에는 앞 구간
      //   응답을 기다려 왕복이 구간 수만큼 쌓였다.
      //   결과는 구간 순서대로 이어 붙인다(각 구간은 서버가 workDate 오름차순) —
      //   직렬일 때와 같은 목록이다. 하나라도 실패하면 전체가 실패다(부분 목록 없음).
      final perRange = await Future.wait(ranges
          .map((r) => _fetchConfirmedRangeComplete(businessId, r.$1, r.$2)));

      return [for (final items in perRange) ...items];
    } catch (e) {
      debugPrint('[PayrollService] getAllOutstandingWages 실패: $e');
      rethrow; // caller가 success-empty와 failure를 구분할 수 있도록
    }
  }

  /// 한 구간을 **끝까지** 읽는다.
  ///
  ///   서버(callableGetAdminAttendances)는 workDate 오름차순으로 최대 10,000건을 주고,
  ///   더 있으면 `limitReached: true` 만 알린다(커서 없음). 예전에는 그 신호를 버려
  ///   잘린 목록이 배너 숫자·전체 미이체 금액이 됐다.
  ///   잘렸으면 받은 마지막 workDate 부터 다시 묻고(그 시각 포함 — id 로 중복 제거),
  ///   더 나아갈 수 없으면(한 시각에 10,000건 초과, 쪽수 상한) 또는 받은 항목을
  ///   읽지 못하면 [PayrollQueryIncomplete] 를 던진다 — 일부를 전체처럼 쓰지 않는다.
  Future<List<AttendanceModel>> _fetchConfirmedRangeComplete(
      String businessId, DateTime start, DateTime end) async {
    const maxPages = 20;
    final byId = <String, AttendanceModel>{};
    var cursorMs = start.millisecondsSinceEpoch;
    for (var page = 0;; page++) {
      if (page >= maxPages) {
        throw const PayrollQueryIncomplete('조회 쪽수 상한을 넘었습니다');
      }
      final result = await _readAttendances({
        'businessId': businessId,
        'startMs': cursorMs,
        'endMs': end.millisecondsSinceEpoch,
        'wageStatus': AttendanceModel.wageConfirmed,
      });
      final rawItems = (result.data['items'] as List? ?? []).whereType<Map>().toList();
      var lastMs = cursorMs;
      final unreadable = <({String id, String type})>[];
      for (final m in rawItems) {
        final raw = _cfHydrate(Map<String, dynamic>.from(m));
        final id = raw.remove('id') as String? ?? '';
        if (id.isEmpty) {
          unreadable.add((id: '(id 없음)', type: 'MISSING_ID'));
          continue;
        }
        AttendanceModel rec;
        try {
          rec = AttendanceModel.fromMap(raw, id);
        } catch (e) {
          // 오류 **유형**만 남긴다 — 메시지에는 값이 섞일 수 있다.
          unreadable.add((id: id, type: e.runtimeType.toString()));
          continue;
        }
        byId[id] = rec;
        final w = rec.workDate.millisecondsSinceEpoch;
        if (w > lastMs) lastMs = w;
      }
      if (unreadable.isNotEmpty) {
        // 읽지 못한 급여를 빼고 세면 그 숫자는 전체가 아니다.
        final err = PayrollQueryIncomplete('읽지 못한 급여 기록이 있습니다', unreadable: unreadable);
        debugPrint('[PAYROLL-INCOMPLETE] ref=${err.reference} biz=$businessId '
            'unreadable=${unreadable.length} '
            '${unreadable.map((u) => '${u.id}:${u.type}').join(',')}');
        throw err;
      }
      if (result.data['limitReached'] != true) break;
      if (lastMs <= cursorMs) {
        throw const PayrollQueryIncomplete('한 시각에 조회 상한을 넘는 기록이 있습니다');
      }
      cursorMs = lastMs;
    }
    final out = byId.values.toList()
      ..sort((a, b) => a.workDate.compareTo(b.workDate));
    return out;
  }

  // [R7-P1-5 후속] `getTotalNotTransferredCount` 를 제거했다.
  //   같은 '미이체' 를 **월 없이 전 기간**으로 세는 세 번째 정의였고, 호출부가
  //   하나도 없었다(홈 배지는 canonical summary 의 unpaidWage 로 옮겨간 뒤였다).
  //   남겨 두면 다음 호출부가 개요·월 상세와 다른 수를 같은 단어로 보여준다.
  //   서버 `callableGetNotTransferredCount` 도 A0(2026-12-03)에서 삭제했다(앱 호출 0).

  // ══════════════════════════════════════════════════════════
  // CSV 내보내기
  // ══════════════════════════════════════════════════════════

  // ══════════════════════════════════════════════════════════
  // 지급방식 변경 요청
  // ══════════════════════════════════════════════════════════

  // Firestore 직접 쿼리 → CF 이전
  // filters.businessId null 반환 PERMISSION_DENIED 방지
  Future<List<PaymentChangeRequestModel>> getPendingChangeRequests(
      String businessId) async {
    try {
      final result = await AlfitApi.instance.wage.getPaymentChangeRequests({
        'businessId': businessId,
        'status': PaymentChangeRequestModel.statusPending,
      });
      final rawItems = (result['items'] as List? ?? []);
      return rawItems
          .whereType<Map>()
          .map((m) {
            final raw = _cfHydrate(Map<String, dynamic>.from(m));
            final id = raw.remove('id') as String? ?? '';
            return PaymentChangeRequestModel.tryFromMap(raw, id);
          })
          .whereType<PaymentChangeRequestModel>()
          .toList();
    } catch (e) {
      // 예전 `return []` — 조회 실패가 '지급방식 변경 요청이 없습니다'로 보여,
      //   처리해야 할 요청이 화면에서 사라졌다(중간정산 목록은 이미 rethrow). 유일한 호출자(급여 지급 현황)는
      //   실패를 '불러오지 못했습니다 · 다시 시도'로 그린다.
      debugPrint('❌ 변경 요청 조회 실패: $e');
      rethrow;
    }
  }

  /// 변경 요청 승인
  /// [5C.1-PCR-02] CF callableApprovePaymentChangeRequest 경유 (권한+트랜잭션 서버 검증)
  Future<void> approveChangeRequest({
    required String requestId,
    required String businessId,
  }) async {
    await ApiTransport.instance.callRaw(ApiFns.callableApprovePaymentChangeRequest, {
      'businessId': businessId,
      'requestId':  requestId,
    });
  }

  /// 변경 요청 거절
  /// [5C.1-PCR-03] CF callableRejectPaymentChangeRequest 경유 (권한+트랜잭션 서버 검증)
  Future<void> rejectChangeRequest({
    required String requestId,
    required String businessId,
    required String rejectReason,
  }) async {
    await ApiTransport.instance.callRaw(ApiFns.callableRejectPaymentChangeRequest, {
      'businessId':   businessId,
      'requestId':    requestId,
      'rejectReason': rejectReason,
    });
  }

  // ══════════════════════════════════════════════════════════
  // 중간정산 요청
  // ══════════════════════════════════════════════════════════

  // createInterimSettlementRequest 제거
  // → 관리자 직접 정산은 callableAdminDirectInterimSettlement CF 경유
  // → 근로자 요청은 callableRequestInterimSettlement CF 경유 (requestInterimSettlement 참고)

  /// 중간정산 요청 생성 (CF 경유) — 서버사이드 ownership 검증
  Future<String> requestInterimSettlement({
    required String applicationId,
    required String businessId,
    required List<String> attendanceIds,
    required int requestedAmount,
    required int netAmount,
    String? requestReason,
    required DateTime periodStart,
    required DateTime periodEnd,
  }) async {
    final result = await AlfitApi.instance.wage.requestInterimSettlement({
      'applicationId': applicationId,
      'businessId': businessId,
      'attendanceIds': attendanceIds,
      'requestedAmount': requestedAmount,
      'netAmount': netAmount,
      if (requestReason != null && requestReason.isNotEmpty)
        'requestReason': requestReason,
      'periodStart': periodStart.toIso8601String(),
      'periodEnd': periodEnd.toIso8601String(),
    });
    return result['settlementRequestId'] as String;
  }

  /// 내 중간정산 요청 목록 조회 (근로자용 CF 경유)
  Future<List<InterimSettlementRequestModel>> getMyInterimSettlements({
    String? businessId,
  }) async {
    try {
      final result = await AlfitApi.instance.wage.getMyInterimSettlements({
        if (businessId != null) 'businessId': businessId,
      });
      final rawItems = (result['items'] as List? ?? []);
      return rawItems
          .whereType<Map>()
          .map((m) {
            final raw = _cfHydrate(Map<String, dynamic>.from(m));
            final id = raw.remove('id') as String? ?? '';
            return InterimSettlementRequestModel.tryFromMap(raw, id);
          })
          .whereType<InterimSettlementRequestModel>()
          .toList();
    } catch (e) {
      // [R8-P7.2] 빈 목록을 돌려주지 않는다. 이건 돈이다 —
      //   조회가 실패했는데 "중간정산 없음"이라고 말하면 근로자는 신청이
      //   사라진 줄 안다. 실제로 이 경로는 workerId+createdAt 복합 인덱스가
      //   없어 계속 INTERNAL 이었고, 그 사실이 빈 목록에 가려져 있었다.
      debugPrint('❌ 내 중간정산 목록 조회 실패: $e');
      rethrow;
    }
  }

  /// 중간정산 승인 (CF 경유) — PENDING → APPROVED + 이체예정일 설정 + 근로자 FCM
  Future<void> approveInterimSettlementWithDate({
    required InterimSettlementRequestModel req,
    required DateTime scheduledTransferDate,
    String? transferNote,
  }) async {
    await ApiTransport.instance.callRaw(ApiFns.callableApproveInterimSettlement, {
      'settlementRequestId': req.id,
      'businessId': req.businessId,
      // CF는 YYYY-MM-DD 형식만 허용 (시간대 혼선 방지)
      'scheduledTransferDate':
          '${scheduledTransferDate.year}-'
          '${scheduledTransferDate.month.toString().padLeft(2, '0')}-'
          '${scheduledTransferDate.day.toString().padLeft(2, '0')}',
      if (transferNote != null && transferNote.isNotEmpty) 'transferNote': transferNote,
    });
  }

  /// 중간정산 이체 처리 (CF 경유) — APPROVED → PROCESSED + attendance wageTransferred (원자적)
  Future<void> processInterimSettlement({
    required InterimSettlementRequestModel req,
    String? transferNote,
  }) async {
    await ApiTransport.instance.callRaw(ApiFns.callableProcessInterimSettlement, {
      'settlementRequestId': req.id,
      'businessId': req.businessId,
      if (transferNote != null && transferNote.isNotEmpty) 'transferNote': transferNote,
    });
  }

  // Firestore 직접 쿼리 → CF 이전
  // PENDING+APPROVED 병렬 쿼리 → CF 서버사이드 병합으로 교체
  Future<List<InterimSettlementRequestModel>> getPendingSettlementRequests(
      String businessId) async {
    try {
      final result = await AlfitApi.instance.wage.getInterimSettlements({'businessId': businessId});
      final rawItems = (result['items'] as List? ?? []);
      return rawItems
          .whereType<Map>()
          .map((m) {
            final raw = _cfHydrate(Map<String, dynamic>.from(m));
            final id = raw.remove('id') as String? ?? '';
            return InterimSettlementRequestModel.tryFromMap(raw, id);
          })
          .whereType<InterimSettlementRequestModel>()
          .toList();
    } catch (e) {
      // [R8-P7.2] 돈이다. 조회가 실패했는데 "정산 요청 없음"으로 보이면
      //   관리자가 처리해야 할 요청이 화면에서 사라진다.
      debugPrint('❌ 중간정산 요청 조회 실패: $e');
      rethrow;
    }
  }

  // approveInterimSettlement 제거
  // → 관리자 직접 정산 경로는 adminDirectSettlement()로 일원화
  // → 근로자 요청 승인 경로는 PayrollPaymentDashboard에서 callableApproveInterimSettlement 직접 호출

  /// 관리자 직접 중간정산 — CF callableAdminDirectInterimSettlement 경유
  /// attendance 이체 + 정산 문서 생성을 서버에서 원자적으로 처리
  ///
  /// [판정294 F294-MONEY-01] 서버는 이번 거래에서 **실제로 이체한 근태만** 정산한다.
  ///   응답 `netAmount` = 그 근태의 실수령 합 · additive `requestedAmount`(서버 이름은 '세전'이지만 Σ finalWage =
  ///   실수령 — AUD-3 M1 · 판정 대기) ·
  ///   `transferredAttendanceIds` · `excluded{id:사유}`. 보낸 [netAmount] 는 새 서버가 쓰지 않는다
  ///   (구서버 호환으로만 보낸다). 결과 해석은 [DirectSettlementResult.fromResponse].
  Future<DirectSettlementResult> adminDirectSettlement({
    required String businessId,
    required String workerId,
    required String workerName,
    required String businessName,
    required String applicationId,
    required List<String> attendanceIds,
    required int netAmount,
  }) async {
    final res = await ApiTransport.instance.callRaw(ApiFns.callableAdminDirectInterimSettlement, {
      'businessId':    businessId,
      'workerId':      workerId,
      'workerName':    workerName,
      'businessName':  businessName,
      'applicationId': applicationId,
      'attendanceIds': attendanceIds,
      'netAmount':     netAmount,
    });
    return DirectSettlementResult.fromResponse(res,
        requestedCount: attendanceIds.length);
  }

  /// APPROVED 중간정산 취소 — attendance lock 해제 + APPROVED → CANCELED
  Future<void> cancelApprovedSettlement({
    required InterimSettlementRequestModel req,
    String? cancelReason,
  }) async {
    await ApiTransport.instance.callRaw(ApiFns.callableCancelApprovedInterimSettlement, {
      'settlementRequestId': req.id,
      'businessId': req.businessId,
      if (cancelReason != null && cancelReason.isNotEmpty) 'cancelReason': cancelReason,
    });
  }

  /// 중간정산 거절
  /// [5C.1-ISR-03] CF callableRejectInterimSettlement 경유 (권한+트랜잭션+알림 서버 처리)
  Future<void> rejectInterimSettlement({
    required InterimSettlementRequestModel req,
    required String rejectReason,
  }) async {
    await ApiTransport.instance.callRaw(ApiFns.callableRejectInterimSettlement, {
      'businessId':   req.businessId,
      'requestId':    req.id,
      'rejectReason': rejectReason,
    });
  }
}

// ─── 관리자 직접 중간정산 결과 ─────────────────────────────────────

/// [판정294 F294-MONEY-01] 직접 정산 제외 사유 → 화면 말. 모르는 코드는 '기타'(개발 용어를 보이지 않는다).
const Map<String, String> directSettlementExcludedReasonLabels = {
  'ALREADY_TRANSFERRED': '이미 이체됨',
  'SETTLEMENT_LOCKED': '정산 진행 중',
  'NOT_CONFIRMED': '급여 마감 전',
  'NON_PAYABLE': '지급할 금액 없음',
  'OTHER_WORKER': '다른 근무자 기록',
  'OTHER_BUSINESS': '다른 사업장 기록',
  'NOT_FOUND': '기록 없음',
};

/// [판정294 F294-MONEY-01] 관리자 직접 중간정산 응답.
///
///   새 서버 여부는 `transferredAttendanceIds` 가 문자열 목록인지로만 가른다. 구서버의 `netAmount` 는
///   Σ finalWage(= 실수령) 이지만 **이미 이체된 근태까지 더해 부풀었을 수 있다**(F294-MONEY-01) — 이번 정산분으로
///   보이면 틀린다. 새 필드가 없거나 모양이 틀리면 금액·제외를 unknown 으로 두고 표시하지 않는다(0원·제외 0건으로 읽지 않는다).
///   예전 주석의 '구서버 netAmount = 세전 합'은 틀렸다(finalWage 는 실수령 · 세전은 wageDetail.totalAmount).
@immutable
class DirectSettlementResult {
  /// 새 서버 분해 응답을 받았는가. false 면 아래 금액·목록은 서버가 말하지 않은 것(unknown)이다.
  final bool hasServerBreakdown;

  /// 이번에 실제로 이체한 근태의 실수령 합(새 서버만).
  final int? netAmount;

  /// 서버 `requestedAmount`(새 서버만 · 표시하지 않는다 — 감사·진단용). 서버 이름은 '세전'이지만 실제 값은
  ///   Σ finalWage = 실수령이다(AUD-3 M1 · 서버 의미 판정 대기 — 세전으로 표시하지 말 것).
  final int? requestedAmount;

  final List<String> transferredIds;

  /// 제외된 근태 id → 서버 사유 코드.
  final Map<String, String> excluded;

  /// 보낸 근태 수.
  final int requestedCount;

  const DirectSettlementResult({
    required this.hasServerBreakdown,
    required this.netAmount,
    required this.requestedAmount,
    required this.transferredIds,
    required this.excluded,
    required this.requestedCount,
  });

  factory DirectSettlementResult.fromResponse(Object? data,
      {required int requestedCount}) {
    final m = data is Map ? data : const {};
    final rawIds = m['transferredAttendanceIds'];
    final ok = rawIds is List && rawIds.every((e) => e is String);
    if (!ok) {
      return DirectSettlementResult(
        hasServerBreakdown: false,
        netAmount: null,
        requestedAmount: null,
        transferredIds: const [],
        excluded: const {},
        requestedCount: requestedCount,
      );
    }
    int? asInt(Object? v) => v is num && v.isFinite ? v.round() : null;
    final ex = <String, String>{};
    final rawEx = m['excluded'];
    if (rawEx is Map) {
      rawEx.forEach((k, v) {
        if (k is String && k.isNotEmpty) ex[k] = v is String ? v : '';
      });
    }
    return DirectSettlementResult(
      hasServerBreakdown: true,
      netAmount: asInt(m['netAmount']),
      requestedAmount: asInt(m['requestedAmount']),
      transferredIds: List<String>.unmodifiable(rawIds.cast<String>()),
      excluded: Map<String, String>.unmodifiable(ex),
      requestedCount: requestedCount,
    );
  }

  bool get hasExclusions => hasServerBreakdown && excluded.isNotEmpty;

  /// 제외 사유 요약 — '이미 이체됨 2 · 정산 진행 중 1'. 사유 순서는 [directSettlementExcludedReasonLabels] 순.
  String excludedSummary() {
    final counts = <String, int>{};
    for (final code in excluded.values) {
      final label = directSettlementExcludedReasonLabels[code] ?? '기타';
      counts[label] = (counts[label] ?? 0) + 1;
    }
    final order = [...directSettlementExcludedReasonLabels.values, '기타'];
    return order
        .where(counts.containsKey)
        .map((l) => '$l ${counts[l]}')
        .join(' · ');
  }

  /// 처리 뒤 한 번 띄우는 안내. 구서버 응답이면 예전 문구 그대로(금액을 단정하지 않는다).
  String toastMessage() {
    if (!hasServerBreakdown) return '중간정산이 처리되었습니다';
    final n = transferredIds.length;
    final amount = netAmount == null ? '' : ' · 실수령 ${FormatHelper.formatWage(netAmount!)}';
    if (!hasExclusions) return '중간정산 $n건을 처리했어요$amount';
    return '중간정산 $n건을 처리했어요$amount\n'
        '${excluded.length}건은 제외됐어요(${excludedSummary()})';
  }
}

// ─── 중간정산 이체 처리 거절 안내 ───────────────────────────────────

/// [AUD-3 M4] 승인된 중간정산은 출근기록을 잠근다. 그 사이 근로자가 급여계좌를 바꾸면 처리 거래가
///   '급여 계좌 스냅샷 확인이 필요합니다: {근태} ({사유})' 로 거절하는데, 지급 계좌 갱신은 잠긴 기록을 건너뛴다
///   (`settlementLocked`). 그래서 길은 '승인 취소' → 지급 계좌 갱신 → 다시 승인뿐이다 — 그 길을 말한다.
///   사유는 서버 `details.code`(새 서버 · `TransferBlockReason` 와 같은 값)를 먼저 쓰고, 없으면(구서버) 문구 끝 괄호의 사유 코드로 가른다.
///   거절 자체(지급 보호)는 풀지 않는다 — 안내 문구만 고른다.
const Set<String> interimProcessStaleSnapshotCodes = {'stalePaymentSnapshot', 'snapshotProvenanceUnknown'};
const Set<String> interimProcessAccountBlockCodes = {'reviewRequired', 'legacyNoSnapshot', 'noAccountSnapshot'};

const String interimProcessStaleSnapshotMessage =
    '승인 뒤 근로자 급여계좌가 바뀌어 처리할 수 없어요.\n'
    "'승인 취소' → 지급 계좌 갱신 → 다시 승인해 주세요. 금액은 그대로예요.";
const String interimProcessAccountBlockMessage =
    '급여계좌 확인이 필요해 이 중간정산을 처리할 수 없습니다.\n'
    "'승인 취소' 후 급여계좌를 확인하고 다시 승인해주세요.";

/// 처리 실패 안내 한 줄. 계좌 스냅샷 거절은 위 안내 · 그 밖의 서버 거절은 서버 문구 그대로
///   (예: '승인 후 급여 금액이 변경되었습니다 … 다시 승인해 주세요') · 모르는 실패는 일반 문구(예외 문자열 0).
String interimProcessErrorMessage(Object error) {
  // 근태 금액 형식 오류(WAGE_VALUE_INVALID · 승인·처리·직접 정산 공용) — 근태 id 가 섞인 서버 문구 대신
  //   다음 할 일(급여 정정)을 말한다. 처리 0 은 그대로다.
  if (wageValueInvalidMessageOf(error) case final wv?) return wv;
  // [12-06 감사8 F4] 시간 초과·연결 끊김 = 서버가 이미 처리했을 수 있다 — '실패'로 단정하지 않는다(호출부가 목록을 다시 읽는다).
  if (error is FirebaseFunctionsException && serverOutcomeUnknownCodes.contains(error.code)) {
    return interimOutcomeUnknownMessage;
  }
  if (error is FirebaseFunctionsException) {
    final msg = error.message ?? '';
    if (error.code == ApiCode.failedPrecondition) {
      // [판정296 §2-7] 서버가 details.code(사유)를 싣는다 — 그 값을 먼저 쓴다. 없으면(구서버) 문구 끝 괄호의 사유로 돌아간다.
      final details = error.details;
      final structured = (details is Map && details['code'] is String) ? details['code'] as String : null;
      final code = structured ?? RegExp(r'\(([A-Za-z]+)\)\s*$').firstMatch(msg.trim())?.group(1);
      if (code != null && interimProcessStaleSnapshotCodes.contains(code)) {
        return interimProcessStaleSnapshotMessage;
      }
      if (code != null && interimProcessAccountBlockCodes.contains(code)) {
        return interimProcessAccountBlockMessage;
      }
    }
    // [판정296] 모르는 사유도 서버 문구 그대로(서버가 말한 사유를 바꾸지 않는다).
    if (msg.isNotEmpty) return msg;
  }
  return '처리에 실패했습니다. 잠시 뒤 다시 시도해주세요.';
}

const String interimOutcomeUnknownMessage = '처리 결과를 확인하지 못했어요 · 목록에서 상태를 확인해 주세요';

// ─── 이체 처리 결과 ───────────────────────────────────────────────

/// 일괄 이체 부분 실패 예외
/// 일부 청크가 성공한 뒤 후속 청크가 실패할 때 throw.
/// [confirmedProcessedCount] = 서버 성공 응답을 받은 청크에서 실제 처리된 건수 합계
///   (실패 청크 내부 결과는 클라이언트에서 알 수 없으므로 0으로 처리)
/// [chunkErrors] = 실패한 청크 에러 메시지 목록
class PartialBatchException implements Exception {
  final int confirmedProcessedCount;
  final List<String> chunkErrors;

  /// [impl_59] 첫 실패 청크의 예외 — 화면이 서버 코드·문구로 안내를 고른다([chunkErrors] 문자열은 기록용).
  final Object? firstError;

  const PartialBatchException({
    required this.confirmedProcessedCount,
    required this.chunkErrors,
    this.firstError,
  });

  @override
  String toString() =>
      '이체 일괄처리 실패 (${chunkErrors.length}개 청크):\n${chunkErrors.join('\n')}';
}

/// [PII-DOC-R0.2] 단건 이체가 서버에서 거절됐다.
///
///   기술 오류가 아니라 **관리자가 복구할 수 있는 업무 상태**다.
///   그래서 예외 메시지를 그대로 토스트에 붙이지 않고, 화면이 [code]로
///   무엇을 해야 하는지 안내한다.
class TransferBlockedException implements Exception {
  final String attendanceId;

  /// 서버 사유 토큰. 구버전 서버 응답이면 null일 수 있다 — 그때도 '알 수 없음'을
  /// '성공'으로 바꾸지는 않는다.
  final String? code;

  const TransferBlockedException({required this.attendanceId, this.code});

  @override
  String toString() =>
      'TransferBlockedException($attendanceId, ${code ?? 'unknown'})';
}

/// markTransferredBatch 처리 결과 — skip 원인 구분
class MarkTransferResult {
  /// 계좌 정보 미확인으로 제외된 attendanceId 목록
  final List<String> bankSkipped;
  /// 승인된 중간정산 lock으로 제외된 attendanceId 목록
  final List<String> settlementLocked;

  /// 이번 호출에서 실제로 이체 처리된 건수.
  ///
  /// 선택 수에서 skip을 뺀 값이 아니다 — 이미 이체돼 있던 건은 skip도 아니라
  /// 그렇게 세면 재시도가 늘 새 이체처럼 보인다.
  final int transferredNow;

  /// 이미 이체돼 있어 아무것도 바뀌지 않은 건.
  final List<String> alreadyTransferred;

  /// [PII-DOC-R0.2] attendanceId → 서버가 말한 제외 **사유** 토큰.
  ///
  ///   예전에는 id만 돌아와서 화면이 전부 "계좌 정보 미확인"이라는 한 문장으로
  ///   번역했다. legacy 급여와 낡은 검토와 중간정산 lock은 각각 관리자가
  ///   할 일이 다른데 같은 말을 듣고 있었다.
  final Map<String, String> blockedReasons;

  const MarkTransferResult({
    required this.bankSkipped,
    required this.settlementLocked,
    this.transferredNow = 0,
    this.alreadyTransferred = const [],
    this.blockedReasons = const {},
  });

  /// 전체 제외된 attendanceId 목록
  List<String> get allSkipped => [...bankSkipped, ...settlementLocked];

  /// 사유별 건수 — 화면이 사유마다 다른 안내를 하기 위한 집계.
  Map<String, int> get reasonCounts {
    final m = <String, int>{};
    for (final r in blockedReasons.values) {
      m[r] = (m[r] ?? 0) + 1;
    }
    return m;
  }
}

// ─── 이체 완료 알림 정보 ──────────────────────────────────────────
// 급여 이체 완료 후 지원자 알림 발송

/// markTransferredBatch 알림 발송용 개별 근무자 정보
class TransferNotificationInfo {
  final String workerUserId;
  /// 알림 문구용 이름. 모르면 null — 서버가 이름 없는 문구를 쓴다(uid·대체 문구를 넣지 않는다).
  final String? workerName;
  final String businessName;
  final String businessId;
  final int finalWage;
  final String? applicationId;
  // CF에서 실제 처리된 attendanceId에만 알림 발송하도록 필터링
  final String attendanceId;

  const TransferNotificationInfo({
    required this.workerUserId,
    this.workerName,
    required this.businessName,
    required this.businessId,
    required this.finalWage,
    required this.attendanceId,
    this.applicationId,
  });
}

/// 급여 이체 완료 후 지원자 알림 발송
/// markTransferredBatch에 전달할 알림 정보 목록을 생성하는 헬퍼
/// - attendanceIds 리스트와 동일 순서로 반환
/// - workerName은 호출 측에서 보유한 캐시(Map[uid, name])를 활용해 채운다
List<TransferNotificationInfo> buildTransferNotificationInfos({
  required List<AttendanceModel> records,
  required Map<String, String> workerNameByUid, // uid → 표시 이름
}) {
  return records.map((r) {
    final wd = r.wageDetail;
    final net = wd?.effectiveNetWage ?? 0;
    return TransferNotificationInfo(
      workerUserId: r.userId,
      // 예전: `?? r.userId` — 이름을 모르면 근로자 uid 가 알림 본문에 들어갔다.
      workerName: workerNameByUid[r.userId],
      businessName: r.businessName,
      businessId: r.businessId,
      finalWage: net,
      attendanceId: r.id,
      applicationId: r.applicationId,
    );
  }).toList();
}
