// [BUNDLE1 · 2026-12-02] 관리자 홈 묶음(callableGetAdminHomeBundle) 앱 쪽 — 회차 허브 · 해석 함수.
//
//   HUB-1  회차 섹션 성공 → 해석 결과 · 개별 경로 0 · 같은 키 두 번째는 개별 경로(한 번만 꺼낸다)
//   HUB-2  인자 불일치(다른 사업장 · 다른 날 · 다른 선택 범위) · 요청 안 한 섹션 → 개별 경로
//   HUB-3  섹션 실패 → 같은 code 의 FirebaseFunctionsException(빈 값 합성 0) · directOnSectionError 면 개별 경로
//   HUB-4  구서버(not-found) → 이 실행에서 묶음 끔 · 그 회차의 꺼냄은 개별 경로 · 다음 begin 은 호출 0
//   HUB-5  다른 계정/옛 회차 echo → 응답 폐기(개별 경로) · 전체 실패(unavailable) → 개별 경로(묶음은 켜진 채)
//   HUB-6  회차 요청 인자 = 홈 범위 그대로(sections · ids · KST 하루 창 · 선택 범위 · 공고 범위)
//   PARSE-1 확정 명단 원자료 → 개별 경로와 같은 거름(단기 확정 · 장기 비대상 제외 · 대기 제외)
//   PARSE-2 근무시간 원자료(loadFromRaw) = 같은 맵 규칙(정규화 · 복합키 · 폴백 순서 · 문서 없음)
//   PARSE-3 공고 준비 원자료(fromBundleFacts) = forBusiness 와 같은 판정(모름은 모름)
//   PARSE-4 사업장 원자료 · flex 슬롯 원자료 Timestamp 복원
// ignore_for_file: depend_on_referenced_packages
import 'package:cloud_firestore/cloud_firestore.dart' show Timestamp;
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/models/core/application_model.dart';
import 'package:ALfit/models/core/business_model.dart';
import 'package:ALfit/services/business_posting_readiness.dart';
import 'package:ALfit/services/firestore_service.dart';
import 'package:ALfit/services/work_detail_time_service.dart';
import 'package:ALfit/utils/format_helper.dart';

Map<String, Object?> _ts(DateTime d) => {'_seconds': d.millisecondsSinceEpoch ~/ 1000, '_nanoseconds': 0};

void main() {
  final hub = AdminHomeBundleHub.instance;
  final day = DateTime(2026, 12, 2);
  final (d0, d1) = FormatHelper.kstDayRange(day);

  setUp(() => hub.debugReset());
  tearDown(() => hub.debugReset());

  AdminHomeRoundRequest req({Set<String>? sections, String? sel}) => AdminHomeRoundRequest(
        uid: 'o1',
        day: day,
        businessIds: const ['b1', 'b2'],
        sections: sections ?? {'summary', 'units', 'attendance'},
        selectedBusinessId: sel,
        postingScopeIds: const ['b1', 'b2'],
      );

  Map<String, dynamic> okResponse(Map<String, dynamic> payload, Map<String, dynamic> sections) => {
        'version': 1,
        'uid': 'o1',
        'generation': payload['generation'],
        'sections': sections,
      };

  Future<T> take<T>(String key, List<String> path, bool Function(AdminHomeRound) m, List<String> log,
          {bool directOnSectionError = false}) =>
      hub.takeOr<T>(key,
          path: path,
          matches: m,
          parse: (d) => d as T,
          direct: () async {
            log.add(key);
            return 'direct' as T;
          },
          directOnSectionError: directOnSectionError);

  test('HUB-1 섹션 성공 → 해석 결과 · 개별 0 · 같은 키 두 번째는 개별', () async {
    final payloads = <Map<String, dynamic>>[];
    hub.debugCall = (p) async {
      payloads.add(p);
      return okResponse(p, {
        'summary': {'ok': true, 'data': 'S'},
        'perBusiness': {
          'b1': {'units': {'ok': true, 'data': 'U1'}},
        },
      });
    };
    hub.begin(req());
    final log = <String>[];
    expect(await take<String>('summary', ['summary'], (r) => AdminHomeBundleHub.hasSection(r, 'summary'), log), 'S');
    expect(await take<String>('units:b1', ['perBusiness', 'b1', 'units'],
        (r) => AdminHomeBundleHub.hasBiz(r, 'b1') && r.dayStartMs == d0.millisecondsSinceEpoch, log), 'U1');
    expect(await take<String>('summary', ['summary'], (r) => true, log), 'direct');
    expect(log, ['summary']);
    expect(payloads, hasLength(1), reason: '묶음 호출 1회');
  });

  test('HUB-2 인자 불일치 · 요청 안 한 섹션 → 개별', () async {
    hub.debugCall = (p) async => okResponse(p, {'summary': {'ok': true, 'data': 'S'}});
    hub.begin(req(sel: 'b1'));
    final log = <String>[];
    expect(await take<String>('summary', ['summary'], (r) => r.req.selectedBusinessId == null, log), 'direct');
    expect(await take<String>('units:b9', ['perBusiness', 'b9', 'units'], (r) => AdminHomeBundleHub.hasBiz(r, 'b9'), log),
        'direct');
    expect(await take<String>('staffing', ['staffing'], (r) => true, log), 'direct', reason: '응답에 없는 섹션');
    expect(log, ['summary', 'units:b9', 'staffing']);
  });

  test('HUB-3 섹션 실패 → 같은 code · directOnSectionError 면 개별', () async {
    hub.debugCall = (p) async => okResponse(p, {
          'summary': {'ok': false, 'code': 'permission-denied', 'message': 'x'},
          'adminTOs': {'ok': false, 'code': 'permission-denied'},
        });
    hub.begin(req());
    final log = <String>[];
    await expectLater(take<String>('summary', ['summary'], (r) => true, log),
        throwsA(isA<FirebaseFunctionsException>().having((e) => e.code, 'code', 'permission-denied')));
    expect(await take<String>('adminTOs', ['adminTOs'], (r) => true, log, directOnSectionError: true), 'direct');
    expect(log, ['adminTOs']);
  });

  test('HUB-4 구서버 not-found → 묶음 끔 · 꺼냄은 개별 · 다음 begin 호출 0', () async {
    var calls = 0;
    hub.debugCall = (p) async {
      calls++;
      throw FirebaseFunctionsException(code: 'not-found', message: 'no fn');
    };
    hub.begin(req());
    final log = <String>[];
    expect(await take<String>('summary', ['summary'], (r) => true, log), 'direct');
    expect(hub.debugUnsupported, isTrue);
    hub.begin(req());
    expect(await take<String>('summary', ['summary'], (r) => true, log), 'direct');
    expect(calls, 1);
  });

  test('HUB-5 다른 계정 echo → 폐기 · 전체 실패 → 개별(묶음은 켜진 채)', () async {
    hub.debugCall = (p) async => {'version': 1, 'uid': 'someone', 'generation': p['generation'],
          'sections': {'summary': {'ok': true, 'data': 'S'}}};
    hub.begin(req());
    final log = <String>[];
    expect(await take<String>('summary', ['summary'], (r) => true, log), 'direct');
    hub.debugCall = (p) async => throw FirebaseFunctionsException(code: 'unavailable', message: 'x');
    hub.begin(req());
    expect(await take<String>('summary', ['summary'], (r) => true, log), 'direct');
    expect(hub.debugUnsupported, isFalse);
  });

  test('HUB-6 회차 요청 인자 = 홈 범위 그대로', () async {
    Map<String, dynamic>? sent;
    hub.debugCall = (p) async {
      sent = p;
      return okResponse(p, {});
    };
    hub.begin(req(sel: 'b2', sections: {'summary', 'adminTOs'}));
    await take<String>('summary', ['summary'], (r) => true, <String>[]);
    expect(sent!['businessIds'], ['b1', 'b2']);
    expect((sent!['sections'] as List).toSet(), {'summary', 'adminTOs'});
    expect(sent!['selectedBusinessId'], 'b2');
    expect(sent!['adminTOsBusinessIds'], ['b1', 'b2']);
    expect(sent!['dayStartMs'], d0.millisecondsSinceEpoch);
    expect(sent!['dayEndMs'], d1.millisecondsSinceEpoch);
    expect(sent!['generation'], startsWith('o1#'));
  });

  Map<String, Object?> wire(String id, String status, {String type = 'short', DateTime? wd, List<String>? days, DateTime? end}) => {
        'id': id, 'toId': 't1', 'slotId': 's1', 'uid': 'w$id', 'businessId': 'b1', 'businessName': '가게', 'toTitle': '공고',
        'status': status, 'selectedWorkType': '피킹', 'startTime': '09:00', 'endTime': '18:00', 'wage': 12000,
        'wageType': 'hourly', 'type': type, 'workDate': _ts(wd ?? d0), 'appliedAt': _ts(d0.subtract(const Duration(days: 3))),
        if (days != null) 'workDays': days,
        if (end != null) 'workEndDate': _ts(end),
      };

  test('PARSE-1 확정 명단 원자료 → 같은 거름', () {
    final wk = FormatHelper.weekday(day);
    final out = ApplicationFirestore.confirmedWorkersFromRaw(date: day, shortRaw: [
      wire('s1', 'CONFIRMED'),
      wire('s2', 'PENDING'),
      wire('s3', 'CONTRACT_PENDING'),
    ], longRaw: [
      wire('l1', 'CONFIRMED', type: 'long_term', wd: d0.subtract(const Duration(days: 30)), days: [wk],
          end: d0.add(const Duration(days: 30))),
      wire('l2', 'CONFIRMED', type: 'long_term', wd: d0.subtract(const Duration(days: 30)), days: const ['없는요일'],
          end: d0.add(const Duration(days: 30))),
    ]);
    expect(out.map((a) => a.id).toList(), ['s1', 's3', 'l1']);
  });

  ApplicationModel app(String id, String? slot, {String workType = '피킹', String toId = 't1'}) => ApplicationModel(
        id: id, uid: 'w', toId: toId, slotId: slot, businessId: 'b1', businessName: '가게', toTitle: '공고',
        selectedWorkType: workType, startTime: '09:00', endTime: '18:00', wage: 1, wageType: 'hourly',
        status: 'CONFIRMED', workDate: day, appliedAt: day);

  test('PARSE-2 근무시간 원자료 → 같은 맵 규칙', () async {
    final map = await WorkDetailTimeService.loadFromRaw(
      [app('a', 's1'), app('b', null, toId: 't2', workType: '상차')],
      slots: {
        't1/s1': [
          {'workType': '피킹', 'startTime': '09:00:00', 'endTime': '18:00:00', 'wage': 11000},
        ],
      },
      tos: {
        't1': [
          {'workType': '피킹', 'startTime': '08:00', 'endTime': '17:00'},
        ],
        't2': [
          {'workType': '상차', 'startTime': '14:00', 'endTime': '18:00', 'breakMinutes': 30},
        ],
      },
      slotMissing: const {},
      toMissing: const {},
    );
    expect(map['피킹_09:00_18:00']['startTime'], '09:00', reason: 'HH:mm:ss → HH:mm');
    expect(map['피킹']['wage'], 11000, reason: '슬롯 값이 폴백 키도 먼저 차지(마스터가 덮지 않음)');
    expect(map['상차_14:00_18:00']['breakMinutes'], 30, reason: '슬롯 없는 지원 → 공고 문서');
    final none = await WorkDetailTimeService.loadFromRaw([app('a', 's1')],
        slots: const {}, tos: const {}, slotMissing: const {'t1/s1'}, toMissing: const {'t1'});
    expect(none, isEmpty, reason: '문서 없음은 빈 맵(직접 읽기와 같은 결과)');
  });

  BusinessModel biz({bool approved = true, String? license}) => BusinessModel(
      id: 'b1', name: '가게', ownerId: 'o1', businessNumber: '0', address: 'a', category: 'c', subCategory: 's',
      isApproved: approved, createdAt: DateTime(2026), businessLicenseImageUrl: license);

  test('PARSE-3 공고 준비 원자료 → 같은 판정(모름은 모름)', () {
    final r1 = BusinessPostingReadiness.fromBundleFacts(biz(), {
      'ownerLegacyLicense': true,
      'employerSeal': true,
      'workTypes': {'ok': true, 'docs': [{'id': 'wt1', 'name': '포장', 'isActive': true, 'displayOrder': 1, 'createdAt': _ts(DateTime.utc(2026, 1, 1))}]},
    });
    expect(r1.isReady, isTrue);
    expect(r1.hasOwnerLegacyLicense, isTrue);
    expect(r1.hasEmployerSeal, isTrue);
    final r2 = BusinessPostingReadiness.fromBundleFacts(biz(license: 'https://x'), {
      'ownerLegacyLicense': true,
      'employerSeal': null,
      'workTypes': {'ok': false},
    });
    expect(r2.hasOwnerLegacyLicense, isFalse, reason: '정식 등록증이 있으면 legacy 를 보지 않는다(forBusiness 와 같다)');
    expect(r2.employerSealUnknown, isTrue);
    expect(r2.workTypesUnknown, isTrue);
    expect(r2.isMissingWorkTypes, isFalse, reason: '못 읽은 것을 없음으로 말하지 않는다');
    final r3 = BusinessPostingReadiness.fromBundleFacts(biz(approved: false), {
      'employerSeal': false,
      'workTypes': {'ok': false},
    });
    expect(r3.workTypesUnknown, isFalse, reason: '미승인은 업무를 읽지 않는다(forBusiness 와 같다)');
    expect(r3.isMissingEmployerSeal, isTrue);
  });

  test('PARSE-4 사업장 · flex 슬롯 원자료 Timestamp 복원', () {
    final list = parseBundleBusinesses({
      'businesses': [
        {'id': 'b1', 'name': '가게', 'ownerId': 'o1', 'isApproved': true, 'createdAt': _ts(DateTime.utc(2026, 1, 1))},
        {'id': 'bad', 'name': 3},
      ],
    });
    expect(list.map((b) => b.id), contains('b1'));
    final slots = parseBundleSlotDocs([
      {'id': 's1', 'date': _ts(DateTime.utc(2026, 12, 1, 15))},
    ]);
    expect(slots.single.id, 's1');
    expect(slots.single.data['date'], isA<Timestamp>());
    expect(slots.single.data.containsKey('id'), isFalse);
  });
}
