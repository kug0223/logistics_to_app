// ignore_for_file: depend_on_referenced_packages
// [N6 · D296-PUB-02] 공개 중 공고의 일반 편집은 publishAt · publishDaysBefore · publishTime 키를 싣지 않는다.
//   (서버가 공개 중 null 을 '즉시 발행'으로 읽어 게시 만료를 '지금 + 기간'으로 밀던 결함 — 서버 S1/S2 는 서버 후보 index 쪽.)
//   P1 장기 공개 · 설명만 → 세 키 없음 · postingDurationDays 는 있음
//   P2 단기 공개 · 설명만 → 세 키 없음
//   P3 공개 전 예약 공고 → 즉시 공개로 저장 → publishAt 키 있음(null = 즉시 전환 · 기존 동작)
//   P4 닫힌 장기 공고 재개 저장 → 세 키 있음(명시 재개 · 기존 동작)
//   하네스는 n5_pub01_edit_publish_payload_test.dart 와 같다(실제 AdminEditTOScreen · callableUpdateTO payload 가로채기).
import 'dart:convert';

import 'package:cloud_firestore_platform_interface/cloud_firestore_platform_interface.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ALfit/models/core/to_model.dart';
import 'package:ALfit/models/core/user_model.dart';
import 'package:ALfit/models/core/work_detail_data.dart';
import 'package:ALfit/providers/notification_provider.dart';
import 'package:ALfit/providers/user_provider.dart';
import 'package:ALfit/screens/business_admin/to_management/edit_to_screen.dart';
import 'package:ALfit/theme/role_theme.dart';
import 'package:ALfit/time/app_clock.dart';

import 'support/visible_text.dart';

class _FakeApp extends Fake with MockPlatformInterfaceMixin implements FirebaseAppPlatform {
  @override
  String get name => defaultFirebaseAppName;
  @override
  FirebaseOptions get options => const FirebaseOptions(apiKey: 'k', appId: 'a', messagingSenderId: 's', projectId: 'p');
}

class _FakeCore extends FirebasePlatform with MockPlatformInterfaceMixin {
  @override
  FirebaseAppPlatform app([String name = defaultFirebaseAppName]) => _FakeApp();
  @override
  Future<FirebaseAppPlatform> initializeApp({String? name, FirebaseOptions? options}) async => _FakeApp();
  @override
  List<FirebaseAppPlatform> get apps => [_FakeApp()];
}

class _Owner extends UserProvider {
  @override
  UserModel? get currentUser => UserModel(uid: 'owner-pub', username: 'owner', name: 'QA 사장', email: 'o@test.local',
      role: UserRole.BUSINESS_ADMIN, businessId: 'biz-pub', createdAt: DateTime(2026, 1, 1));
  @override
  bool get isBusinessAdmin => true;
  @override
  bool get isSubAdmin => false;
  @override
  bool get isAdminMode => true;
  @override
  bool get permissionsLoaded => true;
}

const _desc0 = 'QA-C5-sessionB-20261128';
const _desc1 = 'QA-C5-sessionB-20261128 G4';
const _wd = WorkDetailData(wdId: 'wd-pub', workType: '포장', workTypeIcon: 'box', workTypeColor: '#3859E8',
    workTypeBackgroundColor: '#EEF2FF', wage: 12000, wageType: 'hourly', requiredCount: 1, startTime: '09:00', endTime: '18:00', order: 0);

TOModel _contract({String publishMode = 'immediate', bool isPublished = true, String status = 'ACTIVE', bool isManualClosed = false}) => TOModel(
    id: 'to-pub-c5', businessId: 'biz-pub', businessName: 'QA 물류', type: TOType.contract, title: 'QA SMOKE296 FC5',
    description: _desc0, rangeStart: DateTime(2026, 12, 8), rangeEnd: DateTime(2027, 1, 8),
    workDays: const ['월', '화', '수', '목', '금'], workDetails: const [_wd], totalRequired: 1, editRevision: 3,
    publishMode: publishMode, isPublished: isPublished, status: status, postingDurationDays: 7, isManualClosed: isManualClosed,
    creatorUID: 'owner-pub', createdAt: DateTime(2026, 11, 27));

TOModel _flex() => TOModel(
    id: 'to-pub-s1', businessId: 'biz-pub', businessName: 'QA 물류', type: TOType.flex, title: 'QA SMOKE296 S1',
    description: _desc0, workDetails: const [_wd], totalRequired: 1, totalSlots: 1, editRevision: 2,
    publishMode: 'immediate', isPublished: true, status: 'ACTIVE', hoursBeforeStart: 2,
    creatorUID: 'owner-pub', createdAt: DateTime(2026, 11, 27));

const _fsBase = 'dev.flutter.pigeon.cloud_firestore_platform_interface.FirebaseFirestoreHostApi';
const _cfChannel = 'dev.flutter.pigeon.cloud_functions_platform_interface.CloudFunctionsHostApi.call';

class _Wire {
  final calls = <String, int>{};
  final cf = <Map<String, Object?>>[];

  void install() {
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const codec = FirebaseFirestoreHostApi.codec;
    final meta = PigeonSnapshotMetadata(hasPendingWrites: false, isFromCache: false);
    m.setMockMessageHandler('$_fsBase.queryGet', (msg) async {
      final raw = String.fromCharCodes(msg!.buffer.asUint8List(msg.offsetInBytes, msg.lengthInBytes));
      if (raw.contains('businesses/biz-pub/workTypes')) {
        calls['queryGet workTypes'] = (calls['queryGet workTypes'] ?? 0) + 1;
        return codec.encodeMessage(<Object?>[
          PigeonQuerySnapshot(documents: [
            PigeonDocumentSnapshot(path: 'businesses/biz-pub/workTypes/wt1', data: <String?, Object?>{
              'businessId': 'biz-pub', 'name': '포장', 'icon': 'box', 'color': '#3859E8', 'backgroundColor': '#EEF2FF',
              'displayOrder': 0, 'isActive': true, 'createdAt': Timestamp.fromDate(DateTime(2026, 10, 1))}, metadata: meta),
          ], documentChanges: const [], metadata: meta),
        ]);
      }
      if (raw.contains('slots')) {
        calls['queryGet slots'] = (calls['queryGet slots'] ?? 0) + 1;
        return codec.encodeMessage(<Object?>[
          PigeonQuerySnapshot(documents: [
            PigeonDocumentSnapshot(path: 'tos/to-pub-s1/slots/d20261210', data: <String?, Object?>{
              'toId': 'to-pub-s1', 'date': Timestamp.fromDate(DateTime(2026, 12, 10)), 'status': 'open',
              'workDetails': WorkDetailData.listToFirestore(const [_wd]),
              'workDetailCounts': {'wd-pub': {'confirmedCount': 0, 'pendingCount': 0}},
              'confirmedCount': 0, 'pendingCount': 0, 'editRevision': 0,
              'createdAt': Timestamp.fromDate(DateTime(2026, 11, 27))}, metadata: meta),
          ], documentChanges: const [], metadata: meta),
        ]);
      }
      calls['queryGet other'] = (calls['queryGet other'] ?? 0) + 1;
      return codec.encodeMessage(<Object?>['pub01-blocked', 'query 차단', null]);
    });
    m.setMockMessageHandler('$_fsBase.documentReferenceGet', (msg) async {
      calls['documentReferenceGet'] = (calls['documentReferenceGet'] ?? 0) + 1;
      return codec.encodeMessage(<Object?>[
        PigeonDocumentSnapshot(path: 'tos/to-pub-s1', data: <String?, Object?>{'totalSlots': 1}, metadata: meta),
      ]);
    });
    for (final op in const ['documentReferenceSet', 'documentReferenceUpdate', 'documentReferenceDelete', 'writeBatchCommit',
      'transactionCreate', 'aggregateQuery', 'querySnapshot', 'documentReferenceSnapshot']) {
      m.setMockMessageHandler('$_fsBase.$op', (msg) async {
        calls[op] = (calls[op] ?? 0) + 1;
        return codec.encodeMessage(<Object?>['pub01-blocked', '$op 차단', null]);
      });
    }
    m.setMockMessageHandler(_cfChannel, (msg) async {
      const c = StandardMessageCodec();
      final args = (c.decodeMessage(msg) as List).first as Map;
      final fn = args['functionName'].toString();
      cf.add({'fn': fn, 'parameters': args['parameters']});
      if (fn == 'callableUpdateTO') return c.encodeMessage(<Object?>[<String, Object?>{'success': true}]);
      return c.encodeMessage(<Object?>['failed-precondition', 'pub01 차단',
        <String, Object?>{'code': 'failed-precondition', 'message': 'pub01 차단'}]);
    });
  }

  Map? get updates {
    final u = cf.where((c) => c['fn'] == 'callableUpdateTO').toList();
    return u.isEmpty ? null : ((u.last['parameters'] as Map)['updates'] as Map);
  }
}

Future<void> _settle(WidgetTester t, [int n = 10]) async {
  for (var i = 0; i < n; i++) {
    await t.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _open(WidgetTester t, TOModel to) async {
  t.view.physicalSize = const Size(420, 2600);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
  await t.pumpWidget(MultiProvider(
    providers: [
      ChangeNotifierProvider<UserProvider>(create: (_) => _Owner()),
      ChangeNotifierProvider<NotificationProvider>(create: (_) => NotificationProvider()),
    ],
    child: MaterialApp(
      theme: RoleTheme.businessAdminTheme,
      home: Builder(builder: (ctx) => Scaffold(body: Center(child: TextButton(
          onPressed: () => Navigator.of(ctx).push(MaterialPageRoute(builder: (_) => AdminEditTOScreen(to: to))),
          child: const Text('host'))))),
    ),
  ));
  await t.pump();
  await t.tap(find.text('host'));
  await _settle(t, 16);
  expect(find.byType(AdminEditTOScreen), findsOneWidget);
}

Future<void> _editDescription(WidgetTester t) async {
  final field = find.byWidgetPredicate((w) => w is EditableText && w.controller.text == _desc0);
  final body = find.descendant(of: find.byType(AdminEditTOScreen), matching: find.byType(Scrollable)).first;
  await t.scrollUntilVisible(field, 200, scrollable: body, maxScrolls: 60);
  await t.enterText(find.ancestor(of: field, matching: find.byType(TextField)).first, _desc1);
  await _settle(t, 4);
  FocusManager.instance.primaryFocus?.unfocus();
  await _settle(t, 3);
}

Future<void> _save(WidgetTester t) async {
  await t.tap(findVisibleTextContaining('저장하기').last);
  await _settle(t, 30);
}

void _log(String id, _Wire w) {
  // ignore: avoid_print
  print('PUB01 $id updates=${jsonEncode(w.updates)} calls=${w.calls}');
}

bool _optionSelected(WidgetTester t, String title) {
  // TOPublishSection 의 선택 표시: 선택된 옵션 제목은 primaryColor 굵은 글자 — 제목 글의 색으로 판정
  final f = findVisibleText(title);
  if (f.evaluate().isEmpty) return false;
  final text = t.widget<Text>(f.first);
  final color = text.style?.color;
  final primary = Theme.of(t.element(f.first)).primaryColor;
  return color == primary;
}

void main() {
  // [R6 닫기 · 시험 고정값] 장기 fixture 는 createdAt 11-27 + 게시 7일 = 12-04 만료다. 실제 시계로 돌면 12-05 부터
  //   isPostingExpired → isClosed 가 되어 '닫힌 공고 재개' 저장(status·공개 일정 키 동반)으로 바뀐다 — R6 변경과 무관한 날짜 시한폭탄.
  //   fixture 세션 시각(2026-11-28 10:00 KST)에 공용 시계를 고정해 '공개 중 공고 편집'이라는 원래 뜻을 지킨다(단언은 그대로).
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AppClock.fixForTest(DateTime.utc(2026, 11, 28, 1));
  });
  tearDown(AppClock.resetForTest);
  setUpAll(() async {
    FirebasePlatform.instance = _FakeCore();
    await Firebase.initializeApp();
    await initializeDateFormatting('ko_KR'); // 예약 공개 미리보기(TOPublishSection) 날짜 형식
  });

  const keys = ['publishAt', 'publishDaysBefore', 'publishTime'];

  testWidgets('P1 장기 공개 · 설명만 → 공개 일정 키 없음', (t) async {
    final w = _Wire()..install();
    await _open(t, _contract());
    await _editDescription(t);
    await _save(t);
    _log('P1', w);
    final u = w.updates!;
    for (final k in keys) {
      expect(u.containsKey(k), isFalse, reason: '$k 를 실으면 서버가 공개 중 공고를 즉시 발행으로 다시 읽는다');
    }
    expect(u['postingDurationDays'], 7);
    expect(u['isPublished'], isTrue);
  });

  testWidgets('P2 단기 공개 · 설명만 → 공개 일정 키 없음', (t) async {
    final w = _Wire()..install();
    await _open(t, _flex());
    await _editDescription(t);
    await _save(t);
    _log('P2', w);
    final u = w.updates!;
    for (final k in keys) {
      expect(u.containsKey(k), isFalse);
    }
  });

  testWidgets('P3 공개 전 예약 공고 → 즉시 공개로 저장 → publishAt 키 있음(즉시 전환 · 기존 동작)', (t) async {
    final w = _Wire()..install();
    await _open(t, _contract(publishMode: 'scheduled', isPublished: false, status: 'SCHEDULED'));
    final opt = findVisibleText('즉시 공개');
    final body = find.descendant(of: find.byType(AdminEditTOScreen), matching: find.byType(Scrollable)).first;
    await t.scrollUntilVisible(opt, 200, scrollable: body, maxScrolls: 60);
    await t.tap(opt);
    await _settle(t, 3);
    await _editDescription(t);
    await _save(t);
    _log('P3', w);
    final u = w.updates!;
    expect(u.containsKey('publishAt'), isTrue);
    expect(u['publishAt'], isNull);
    expect(u['publishMode'], 'immediate');
  });

  testWidgets('P4 닫힌 장기 공고 재개 저장 → 공개 일정 키 있음(명시 재개 · 기존 동작)', (t) async {
    final w = _Wire()..install();
    await _open(t, _contract(isManualClosed: true, status: 'CLOSED'));
    await _editDescription(t);
    await _save(t);
    _log('P4', w);
    final u = w.updates!;
    for (final k in keys) {
      expect(u.containsKey(k), isTrue, reason: '재개는 예전처럼 보낸다');
    }
    expect(u['status'], 'ACTIVE');
    expect(u['isManualClosed'], isFalse);
  });
}
