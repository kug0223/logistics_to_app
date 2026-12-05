// ignore_for_file: depend_on_referenced_packages
// [U304b perf1 · 2026-12-02] 관리자 다이얼로그 첫 로딩 — 라운드 앞당김(L1) · 파이프라인 · 직전 결과(L2)
//
// 고정하는 것
//   PF-A1  당일 명단 — 근태 원천이 확정자 응답 전에 출발한다(L1)
//   PF-A2  당일 명단 — 사용자·계약 읽기는 인력 현황을 기다리지 않고, 명단은 인력 현황 전에 보인다
//   PF-A3  당일 명단 — 확정자 0명이면 근태 실패가 화면을 실패로 만들지 않는다(빈 명단 의미 유지)
//   PF-A4  당일 명단 — 같은 계정·사업장·날짜를 다시 열면 직전 결과를 잠근 채 먼저 보이고 새 결과로 바꾼다
//   PF-A5  당일 명단 — 다시 읽기가 실패하면 직전 결과를 버리고 실패 화면(이전 값으로 덮지 않음)
//   PF-A6  당일 명단 — 다른 계정이면 직전 결과를 쓰지 않는다
//   PF-D1  업무별 현황 — 같은 날 근태·주간 근태가 지원자 응답 전에 출발한다(L1)
//   PF-D2  업무별 현황 — 사용자·계약 읽기는 인력 현황을 기다리지 않는다
//   PF-D3  업무별 현황 — 직전 결과를 잠근 채 먼저 보이고(확인 시각 표시) 새 결과로 바꾼다
//   PF-D4  업무별 현황 — 다시 읽기 실패는 직전 결과를 버리고 실패 화면
//   PF-C1~3 캐시 — 만료 · 상한 · 로그아웃 정리 / PF-P1 PerfLog.timed 꺼진 빌드 통과
import 'dart:async';
import 'dart:io';

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:provider/provider.dart';

import 'package:ALfit/models/core/application_model.dart';
import 'package:ALfit/services/contract_service.dart';
import 'package:ALfit/models/core/attendance_model.dart';
import 'package:ALfit/models/core/business_member_model.dart';
import 'package:ALfit/models/core/business_model.dart';
import 'package:ALfit/models/core/user_model.dart';
import 'package:ALfit/models/core/work_detail_data.dart';
import 'package:ALfit/models/ui/day_staffing_row.dart';
import 'package:ALfit/providers/user_provider.dart';
import 'package:ALfit/screens/business_admin/dialogs/attendance_status_dialog.dart';
import 'package:ALfit/screens/business_admin/dialogs/attendance_reads.dart';
import 'package:ALfit/screens/business_admin/dialogs/day_applicants_dialog.dart';
import 'package:ALfit/screens/business_admin/dialogs/day_applicants_reads.dart';
import 'package:ALfit/utils/format_helper.dart';
import 'package:ALfit/utils/dialog_snapshot_cache.dart';
import 'package:ALfit/utils/perf_log.dart';
import 'package:ALfit/utils/sensitive_cache_cleanup.dart';
import 'support/visible_text.dart';

class _FakeApp extends Fake
    with MockPlatformInterfaceMixin
    implements FirebaseAppPlatform {
  @override
  String get name => defaultFirebaseAppName;
  @override
  FirebaseOptions get options => const FirebaseOptions(
      apiKey: 'k', appId: 'a', messagingSenderId: 's', projectId: 'p');
}

class _FakeCore extends FirebasePlatform with MockPlatformInterfaceMixin {
  @override
  FirebaseAppPlatform app([String name = defaultFirebaseAppName]) => _FakeApp();
  @override
  Future<FirebaseAppPlatform> initializeApp({
    String? name,
    FirebaseOptions? options,
  }) async =>
      _FakeApp();
  @override
  List<FirebaseAppPlatform> get apps => [_FakeApp()];
}

/// 초대 조회는 `canManageTo` 가 있어야 **호출 자체가 일어난다**
/// (NO_PERMISSION != ERROR). 테스트에서 그 분기를 타려면 권한이 필요한데
/// `UserProvider` 에 사용자를 주입하는 seam 이 없다 — 권한 판정만 연다.
class _PermissiveProvider extends UserProvider {
}

/// `canManageTo` 만 없는 관리자 — 초대 게이트가 닫힌 상태.
class _NoInviteProvider extends UserProvider {
}

const _biz = 'biz1';
final _day = () {
  final t = DateTime.now().add(const Duration(days: 1));
  return DateTime(t.year, t.month, t.day);
}();
final _dayKey = FormatHelper.kstDayKeyOfCivil(_day);

Map<String, dynamic> _ts(DateTime d) =>
    {'_seconds': d.millisecondsSinceEpoch ~/ 1000, '_nanoseconds': 0};

BusinessModel _business() => BusinessModel(
      id: _biz,
      name: '테스트 사업장',
      businessNumber: '000-00-00000',
      category: '음식점',
      subCategory: '한식',
      address: '서울특별시 강남구 테헤란로 1',
      ownerId: 'owner1',
      createdAt: DateTime(2026, 1, 1),
    );

UserModel _user(String uid, String name) => UserModel(
      uid: uid,
      username: name,
      name: name,
      email: '$uid@example.com',
      role: UserRole.USER,
      createdAt: DateTime(2026, 1, 1),
    );

DayStaffingRow _row() => DayStaffingRow(
      toId: 'to1',
      toTitle: '공고',
      slotId: 'slot1',
      wdId: 'wd1',
      workType: '홀서빙',
      startTime: '09:00',
      endTime: '18:00',
      requiredCount: 2,
      confirmedCount: 1,
      pendingCount: 0,
    );

String _texts(WidgetTester tester) => tester
    .widgetList<Text>(find.byType(Text))
    .map((t) => t.data ?? t.textSpan?.toPlainText() ?? '')
    .where((s) => s.isNotEmpty)
    .join(' | ');

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 40; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}


/// 직전 결과 키에 쓰는 로그인 uid 를 주는 관리자.
class _UidProvider extends _PermissiveProvider {
  _UidProvider(this.uid);
  final String uid;
  @override
  UserModel? get currentUser => UserModel(
        uid: uid,
        username: '관리자',
        name: '관리자',
        email: '$uid@example.com',
        role: UserRole.BUSINESS_ADMIN,
        createdAt: DateTime(2026, 1, 1),
      );
}

ApplicationModel _app({
  required String id,
  required String uid,
  required String status,
}) =>
    ApplicationModel(
      id: id,
      toId: 'to1',
      slotId: 'slot1',
      wdId: 'wd1',
      businessId: _biz,
      businessName: '테스트 사업장',
      toTitle: '공고',
      uid: uid,
      applicantName: '근로자 $uid',
      status: status,
      appliedAt: _day,
      workDate: _day,
      selectedWorkType: '홀서빙',
      startTime: '09:00',
      endTime: '18:00',
      wage: 12000,
      wageType: 'hourly',
    );

Map<String, dynamic> _appMap({required String id, required String uid}) => {
      'id': id,
      'uid': uid,
      'toId': 'to1',
      'slotId': 'slot1',
      'businessId': _biz,
      'wdId': 'wd1',
      'workDetailId': 'wd-a',
      'status': 'CONFIRMED',
      'type': 'short_term',
      'selectedWorkType': '홀서빙',
      'startTime': '09:00',
      'endTime': '18:00',
      'workDate': _ts(_dayKey),
      'createdAt': _ts(_dayKey),
      'appliedAt': _ts(_dayKey),
    };


class _AttReads {
  final List<String> calls = [];
  Completer<void>? appsGate;
  Completer<void>? staffingGate;
  bool emptyRoster = false;
  bool failAttendance = false;
  bool failApplications = false;

  AttendanceReads build() => AttendanceReads(
        applicationsPaged: (payload) async {
          calls.add('apps');
          if (appsGate != null) await appsGate!.future;
          if (failApplications) throw StateError('applications read failed');
          if (payload['type'] != null || emptyRoster) return const [];
          return [_appMap(id: 'a1', uid: 'u1')];
        },
        workTypeDocs: (_) async => const {},
        adminAttendances:
            ({required businessId, required startMs, required endMs}) async {
          calls.add('attendance');
          if (failAttendance) throw StateError('attendance read failed');
          return const [];
        },
        workDetailTimes: (_) async {
          calls.add('workTimes');
          return const {};
        },
        usersBatch: ({required uids, required businessId}) async {
          calls.add('users');
          return {for (final u in uids) u: _user(u, '근로자 $u')};
        },
        contractStatus: ({required appIds, required businessId}) async {
          calls.add('contract');
          return ContractStatusBatch(
              statuses: {for (final id in appIds) id: 'signed'});
        },
        dayStaffing: ({required businessId, required dayStartMs}) async {
          calls.add('staffing');
          if (staffingGate != null) await staffingGate!.future;
          return [_row()];
        },
        businessById: (_) async => _business(),
        businessNames: (ids) async => {for (final i in ids) i: '테스트 사업장'},
      );
}

Widget _attHost(_AttReads r, {String uid = 'admin1'}) => MaterialApp(
      home: ChangeNotifierProvider<UserProvider>(
        create: (_) => _UidProvider(uid),
        child: Scaffold(
          body: AttendanceStatusDialog(
            date: _day,
            businessIds: const [_biz],
            initialBusinessId: _biz,
            reads: r.build(),
          ),
        ),
      ),
    );

Future<void> _pumps(WidgetTester tester, [int n = 5]) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

class _DayReads {
  final List<String> calls = [];
  Completer<void>? baseGate;
  Completer<void>? staffingGate;
  bool failPending = false;

  DayApplicantsReads build() => DayApplicantsReads(
        pendingApplications:
            ({required date, required businessId, purpose}) async {
          calls.add('pending');
          if (baseGate != null) await baseGate!.future;
          if (failPending) throw StateError('pending read failed');
          return [_app(id: 'a1', uid: 'u1', status: 'PENDING')];
        },
        confirmedWorkers: ({required date, required businessId}) async {
          calls.add('confirmed');
          if (baseGate != null) await baseGate!.future;
          return [_app(id: 'a2', uid: 'u2', status: 'CONFIRMED')];
        },
        dayStaffing: ({required businessId, required dayStartMs}) async {
          calls.add('staffing');
          if (staffingGate != null) await staffingGate!.future;
          return [_row()];
        },
        dayInvitations: ({required date, required businessId}) async =>
            const <ApplicationModel>[],
        hasWorkedMap: ({required businessId, required date}) async {
          calls.add('hasWorked');
          return const {};
        },
        noShowApplicationIds: ({required businessId, required date}) async {
          calls.add('noShow');
          return <String>{};
        },
        usersBatch: (uids, {required businessId, purpose}) async {
          calls.add('users');
          return {for (final u in uids) u: _user(u, '근로자 $u')};
        },
        weeklyAttendance: ({required businessId, required weekStart,
                required weekEnd}) async {
          calls.add('weekly');
          return <String, List<AttendanceModel>>{};
        },
        slotWorkDetailCapacities: (toId, slotId) async => const {'wd1': 2},
        slotWorkDetails: (toId, slotId) async => <WorkDetailData>[],
        to: (toId) async => null,
        contractStatusBatch: (ids, {required businessId}) async {
          calls.add('contract');
          return const ContractStatusBatch();
        },
      );
}

Widget _dayHost(_DayReads r, {String uid = 'admin1'}) =>
    ChangeNotifierProvider<UserProvider>(
      create: (_) => _UidProvider(uid),
      child: MaterialApp(
        home: Scaffold(
          body: DayApplicantsDialog(
            date: _day,
            businessIds: const [_biz],
            businesses: [_business()],
            reads: r.build(),
          ),
        ),
      ),
    );

bool _hasWorkerName(WidgetTester tester) {
  final t = _texts(tester);
  return t.contains('근로자 u1') || t.contains('근로자 u2');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    FirebasePlatform.instance = _FakeCore();
    await Firebase.initializeApp();
    await initializeDateFormatting('ko_KR', null);
  });

  setUp(() {
    DialogSnapshotCache.clearAll();
    DialogSnapshotCache.debugForceEnabled = false;
    DialogSnapshotCache.debugClock = null;
  });
  tearDown(() {
    DialogSnapshotCache.clearAll();
    DialogSnapshotCache.debugForceEnabled = false;
    DialogSnapshotCache.debugClock = null;
  });

  group('당일 명단(AttendanceStatusDialog) — 첫 로딩', () {
    testWidgets('PF-A1 근태 원천은 확정자 응답 전에 출발한다(L1)', (tester) async {
      final r = _AttReads()..appsGate = Completer<void>();
      await tester.pumpWidget(_attHost(r));
      await _pumps(tester);
      expect(r.calls, contains('attendance'),
          reason: '근태 원천은 사업장·날짜만 필요하다 — 1라운드에서 출발해야 한다');
      expect(r.calls, isNot(contains('users')),
          reason: '사용자 읽기는 여전히 확정자 명단 뒤다');
      r.appsGate!.complete();
      await _settle(tester);
      expect(_texts(tester).contains('정상 | 1'), isTrue);
    });

    testWidgets('PF-A2 사용자·계약은 인력 현황을 기다리지 않고, 명단이 먼저 보인다', (tester) async {
      final r = _AttReads()..staffingGate = Completer<void>();
      await tester.pumpWidget(_attHost(r));
      await _settle(tester);
      expect(r.calls, containsAll(<String>['users', 'contract', 'workTimes']));
      expect(_texts(tester).contains('정상 | 1'), isTrue,
          reason: '인력 현황(종료 여부)이 늦어도 명단은 앉는다 — 종료 여부는 그동안 모름');
      r.staffingGate!.complete();
      await _settle(tester);
      expect(_texts(tester).contains('정상 | 1'), isTrue);
    });

    testWidgets('PF-A3 확정자 0명이면 근태 실패가 화면 실패가 아니다', (tester) async {
      final r = _AttReads()
        ..emptyRoster = true
        ..failAttendance = true;
      await tester.pumpWidget(_attHost(r));
      await _settle(tester);
      expect(findVisibleText('확정된 근무자가 없습니다'), findsWidgets,
          reason: '예전에는 확정자 0명이면 근태를 묻지 않았다 — 빈 명단 의미 그대로');
      expect(findVisibleText('근무자 명단을 불러오지 못했습니다'), findsNothing);
    });

    testWidgets('PF-A4 다시 열면 직전 결과를 잠근 채 먼저 보이고 새 결과로 바꾼다', (tester) async {
      DialogSnapshotCache.debugForceEnabled = true;
      final r1 = _AttReads();
      await tester.pumpWidget(_attHost(r1));
      await _settle(tester);
      expect(DialogSnapshotCache.length, 1);
      await tester.pumpWidget(const SizedBox());
      await _pumps(tester, 2);

      final r2 = _AttReads()..appsGate = Completer<void>();
      await tester.pumpWidget(_attHost(r2));
      await _pumps(tester);
      expect(find.byKey(const ValueKey('att-snapshot-body')), findsOneWidget);
      expect(_texts(tester).contains('확인 기준 · 새로 불러오는 중'), isTrue);
      expect(_texts(tester).contains('정상 | 1'), isTrue, reason: '직전 명단이 보인다');
      expect(find.byType(AbsorbPointer), findsWidgets);
      r2.appsGate!.complete();
      await _settle(tester);
      expect(find.byKey(const ValueKey('att-snapshot-body')), findsNothing);
      expect(_texts(tester).contains('확인 기준 · 새로 불러오는 중'), isFalse);
      expect(_texts(tester).contains('정상 | 1'), isTrue);
    });

    testWidgets('PF-A5 다시 읽기 실패는 직전 결과를 버리고 실패 화면', (tester) async {
      DialogSnapshotCache.debugForceEnabled = true;
      await tester.pumpWidget(_attHost(_AttReads()));
      await _settle(tester);
      await tester.pumpWidget(const SizedBox());
      await _pumps(tester, 2);
      final r2 = _AttReads()..failApplications = true;
      await tester.pumpWidget(_attHost(r2));
      await _settle(tester);
      expect(find.byKey(const ValueKey('att-snapshot-body')), findsNothing);
      expect(_texts(tester).contains('정상 | 1'), isFalse,
          reason: '모름을 이전 값으로 덮지 않는다');
    });

    testWidgets('PF-A6 다른 계정이면 직전 결과를 쓰지 않는다', (tester) async {
      DialogSnapshotCache.debugForceEnabled = true;
      await tester.pumpWidget(_attHost(_AttReads(), uid: 'admin1'));
      await _settle(tester);
      await tester.pumpWidget(const SizedBox());
      await _pumps(tester, 2);
      final r2 = _AttReads()..appsGate = Completer<void>();
      await tester.pumpWidget(_attHost(r2, uid: 'admin2'));
      await _pumps(tester);
      expect(find.byKey(const ValueKey('att-snapshot-body')), findsNothing);
      expect(_texts(tester).contains('정상 | 1'), isFalse);
      r2.appsGate!.complete();
      await _settle(tester);
    });
  });

  group('업무별 현황(DayApplicantsDialog) — 첫 로딩', () {
    testWidgets('PF-D1 같은 날 근태·주간 근태는 지원자 응답 전에 출발한다(L1)', (tester) async {
      final r = _DayReads()..baseGate = Completer<void>();
      await tester.pumpWidget(_dayHost(r));
      await _pumps(tester);
      expect(r.calls, containsAll(<String>['noShow', 'weekly']),
          reason: '사업장·날짜만 필요한 근태는 1라운드에서 출발해야 한다');
      expect(r.calls, isNot(contains('users')));
      r.baseGate!.complete();
      await _settle(tester);
      expect(_hasWorkerName(tester), isTrue);
    });

    testWidgets('PF-D2 사용자·계약은 인력 현황을 기다리지 않는다', (tester) async {
      final r = _DayReads()..staffingGate = Completer<void>();
      await tester.pumpWidget(_dayHost(r));
      await _pumps(tester, 10);
      expect(r.calls, containsAll(<String>['users', 'contract']),
          reason: '2단계는 지원자·확정자·초대만 기다린다');
      r.staffingGate!.complete();
      await _settle(tester);
      expect(_hasWorkerName(tester), isTrue);
    });

    testWidgets('PF-D3 다시 열면 직전 결과를 잠근 채 먼저 보이고 새 결과로 바꾼다', (tester) async {
      DialogSnapshotCache.debugForceEnabled = true;
      await tester.pumpWidget(_dayHost(_DayReads()));
      await _settle(tester);
      expect(DialogSnapshotCache.length, 1);
      await tester.pumpWidget(const SizedBox());
      await _pumps(tester, 2);

      final r2 = _DayReads()..baseGate = Completer<void>();
      await tester.pumpWidget(_dayHost(r2));
      await _pumps(tester);
      expect(find.byKey(const ValueKey('day-applicants-snapshot-basis')), findsOneWidget);
      expect(find.byKey(const ValueKey('day-applicants-refresh-after-mutation')),
          findsOneWidget, reason: '처리 뒤 다시 읽기와 같은 잠금 상태');
      expect(_hasWorkerName(tester), isTrue, reason: '직전 명단이 보인다');
      r2.baseGate!.complete();
      await _settle(tester);
      expect(find.byKey(const ValueKey('day-applicants-snapshot-basis')), findsNothing);
      expect(find.byKey(const ValueKey('day-applicants-refresh-after-mutation')), findsNothing);
      expect(_hasWorkerName(tester), isTrue);
    });

    testWidgets('PF-D4 다시 읽기 실패는 직전 결과를 버리고 실패 화면', (tester) async {
      DialogSnapshotCache.debugForceEnabled = true;
      await tester.pumpWidget(_dayHost(_DayReads()));
      await _settle(tester);
      await tester.pumpWidget(const SizedBox());
      await _pumps(tester, 2);
      final r2 = _DayReads()..failPending = true;
      await tester.pumpWidget(_dayHost(r2));
      await _settle(tester);
      expect(find.byKey(const ValueKey('day-applicants-snapshot-basis')), findsNothing);
      expect(_hasWorkerName(tester), isFalse, reason: '모름을 이전 값으로 덮지 않는다');
    });
  });

  group('직전 결과 캐시 · 계측', () {
    test('PF-C1 만료된 값은 꺼내지 않는다', () {
      var now = DateTime(2026, 12, 2, 10);
      DialogSnapshotCache.debugClock = () => now;
      final k = DialogSnapshotCache.key('att', 'u', 'b', DateTime(2026, 12, 2));
      DialogSnapshotCache.write(k, 'v');
      expect(DialogSnapshotCache.read<String>(k)?.value, 'v');
      now = now.add(DialogSnapshotCache.maxAge + const Duration(seconds: 1));
      expect(DialogSnapshotCache.read<String>(k), isNull);
      expect(DialogSnapshotCache.length, 0);
    });

    test('PF-C2 항목 상한 — 가장 오래 쓰지 않은 것부터 버린다', () {
      for (var i = 0; i < DialogSnapshotCache.maxEntries + 2; i++) {
        DialogSnapshotCache.write('k$i', 'v$i');
      }
      expect(DialogSnapshotCache.length, DialogSnapshotCache.maxEntries);
      expect(DialogSnapshotCache.read<String>('k0'), isNull);
      expect(DialogSnapshotCache.read<String>('k${DialogSnapshotCache.maxEntries + 1}'),
          isNotNull);
    });

    test('PF-C3 로그아웃 정리가 직전 결과를 지운다', () async {
      final tmp = await Directory.systemTemp.createTemp('pf_c3_');
      SensitiveCacheCleanup.cacheRootOverride = () async => tmp;
      SensitiveCacheCleanup.emptyDiskImageCacheOverride = () async {};
      try {
        DialogSnapshotCache.write('k', 'v');
        SensitiveCacheCleanup.onSignOut();
        expect(DialogSnapshotCache.length, 0);
        await Future<void>.delayed(const Duration(milliseconds: 20));
      } finally {
        SensitiveCacheCleanup.cacheRootOverride = null;
        SensitiveCacheCleanup.emptyDiskImageCacheOverride = null;
        await tmp.delete(recursive: true);
      }
    });

    test('PF-P1 PerfLog.timed — 꺼진 빌드는 결과·오류를 그대로 통과시킨다', () async {
      expect(PerfLog.enabled, const bool.fromEnvironment('ALFIT_PERF'));
      expect(await PerfLog.timed('PERF_DLG.call', 'x', () async => 7), 7);
      await expectLater(
          PerfLog.timed<int>('PERF_DLG.call', 'x', () async => throw StateError('e')),
          throwsStateError);
      if (!PerfLog.enabled) expect(PerfLog.span(), isNull);
    });
  });
}
