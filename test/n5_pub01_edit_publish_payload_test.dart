// ignore_for_file: depend_on_referenced_packages
// [D296-PUB-01] 공개 공고를 수정 화면에서 '설명만' 바꿔 저장할 때 화면이 서버(callableUpdateTO)로 보내는 payload.
//   실제 AdminEditTOScreen 을 띄우고 Functions 채널에서 payload 를 가로채 기록한다(쓰기 0 · 서버 응답 {success:true}).
//   Firestore 는 workTypes · 슬롯 · 공고 문서 읽기만 고정 응답, 그 밖은 차단·계수.
//   L1 장기 공개 · 설명만 → 공개 유지(isPublished true · status 없음)
//   [N5 · 판정302] 제출 준비 시험의 L2('선택지 없음')는 성공 기준으로 쓰지 않는다 — 공개 → 비공개는 허용 + 영향 확인창.
//   L2a 장기 공개 · '미공개 저장' 선택 → 저장 → 확인창 · 취소 → 쓰기 0 · 편집 화면·공개 설정 그대로
//   L2b 같은 경로 · 확인 → 비공개 payload 1회(workDetails 미변경이면 키 없음) · 화면 닫힘
//   L3 장기 공개인데 문서 publishMode 가 'draft' 로 남은 경우(데이터 어긋남) → 처음 선택 = 즉시 공개 → 설명만 저장해도 공개 유지
//   D1 아직 공개 전(draft) 공고 · 설명만 → 확인창 없이 미공개 저장 · workDetails 키 없음
//   S1 단기 공개 · 설명만 → 공개 유지
import 'dart:convert';

import 'package:cloud_firestore_platform_interface/cloud_firestore_platform_interface.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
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

TOModel _contract({String publishMode = 'immediate', bool isPublished = true, String status = 'ACTIVE'}) => TOModel(
    id: 'to-pub-c5', businessId: 'biz-pub', businessName: 'QA 물류', type: TOType.contract, title: 'QA SMOKE296 FC5',
    description: _desc0, rangeStart: DateTime(2026, 12, 8), rangeEnd: DateTime(2027, 1, 8),
    workDays: const ['월', '화', '수', '목', '금'], workDetails: const [_wd], totalRequired: 1, editRevision: 3,
    publishMode: publishMode, isPublished: isPublished, status: status, postingDurationDays: 7,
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
  });

  testWidgets('L1 장기 공개 — 설명만 바꿔 저장 → 공개 유지 payload', (t) async {
    final w = _Wire()..install();
    await _open(t, _contract());
    expect(_optionSelected(t, '즉시 공개'), isTrue, reason: '문서 publishMode(immediate)로 초기화');
    await _editDescription(t);
    await _save(t);
    _log('L1', w);
    final u = w.updates!;
    expect(u['description'], _desc1);
    expect(u['isPublished'], isTrue);
    expect(u['publishMode'], 'immediate');
    expect(u.containsKey('status'), isFalse);
  });

  Future<void> pickDraftAndSave(WidgetTester t) async {
    final draftOpt = findVisibleText('미공개 저장');
    final body = find.descendant(of: find.byType(AdminEditTOScreen), matching: find.byType(Scrollable)).first;
    await t.scrollUntilVisible(draftOpt, 200, scrollable: body, maxScrolls: 60);
    expect(draftOpt, findsOneWidget, reason: '판정302 — 공개 중 공고도 미공개 선택지는 남는다');
    await t.tap(draftOpt);
    await _settle(t, 3);
    await _editDescription(t);
    await _save(t);
  }

  testWidgets('L2a 장기 공개 · 미공개 선택 → 확인창 · 취소 → 쓰기 0 · 화면·설정 유지', (t) async {
    final w = _Wire()..install();
    await _open(t, _contract());
    await pickDraftAndSave(t);
    expect(findVisibleText('공고를 비공개로 바꿀까요?'), findsOneWidget, reason: '영향 확인창');
    expect(findVisibleTextContaining('일자리 목록에서 숨겨집니다'), findsOneWidget);
    expect(findVisibleTextContaining('기존 지원과 확정된 근무는 유지됩니다'), findsOneWidget);
    expect(w.updates, isNull, reason: '확인 전 쓰기 0');
    await t.tap(findVisibleText('취소').last);
    await _settle(t, 10);
    _log('L2a', w);
    expect(w.cf.where((c) => c['fn'] == 'callableUpdateTO'), isEmpty, reason: '취소 → callableUpdateTO 0');
    expect(find.byType(AdminEditTOScreen), findsOneWidget, reason: '편집 화면 유지');
    expect(_optionSelected(t, '미공개 저장'), isTrue, reason: '공개 설정 선택 그대로(되돌리지 않음)');
    expect(findVisibleText('공고를 비공개로 바꿀까요?'), findsNothing);
  });

  testWidgets('L2b 장기 공개 · 미공개 선택 → 확인 → 비공개 payload 1회 · workDetails 키 없음', (t) async {
    final w = _Wire()..install();
    await _open(t, _contract());
    await pickDraftAndSave(t);
    await t.tap(findVisibleText('비공개로 저장'));
    await _settle(t, 20);
    _log('L2b', w);
    final ups = w.cf.where((c) => c['fn'] == 'callableUpdateTO').toList();
    expect(ups.length, 1);
    final u = w.updates!;
    expect(u['publishMode'], 'draft');
    expect(u['isPublished'], isFalse);
    expect(u['status'], 'DRAFT');
    expect(u['description'], _desc1);
    expect(u.containsKey('workDetails'), isFalse, reason: '업무를 건드리지 않았으면 싣지 않는다(확정자 guard 오거절 방지)');
    expect(find.byType(AdminEditTOScreen), findsNothing, reason: '저장 뒤 화면 닫힘');
  });

  testWidgets('L3 장기 공개인데 문서 publishMode=draft — 설명만 저장해도 공개 유지', (t) async {
    final w = _Wire()..install();
    await _open(t, _contract(publishMode: 'draft'));
    expect(_optionSelected(t, '즉시 공개'), isTrue, reason: '공개 중 + draft 어긋남 → 즉시 공개로 시작');
    expect(_optionSelected(t, '미공개 저장'), isFalse);
    // ignore: avoid_print
    print('PUB01 L3 initial 즉시=${_optionSelected(t, '즉시 공개')} 미공개=${_optionSelected(t, '미공개 저장')}');
    await _editDescription(t);
    await _save(t);
    _log('L3', w);
    final u = w.updates!;
    expect(u['isPublished'], isTrue, reason: '문서가 어긋나도 공개 중인 공고를 비공개로 돌리지 않는다');
    expect(u['status'], isNot('DRAFT'));
    expect(u['publishMode'], isNot('draft'));
    expect(findVisibleText('공고를 비공개로 바꿀까요?'), findsNothing);
  });

  testWidgets('D1 공개 전(draft) 공고 · 설명만 → 확인창 없이 미공개 저장 · workDetails 키 없음', (t) async {
    final w = _Wire()..install();
    await _open(t, _contract(publishMode: 'draft', isPublished: false, status: 'DRAFT'));
    expect(_optionSelected(t, '미공개 저장'), isTrue, reason: '공개 전 draft 는 그대로 미공개로 시작');
    await _editDescription(t);
    await _save(t);
    _log('D1', w);
    expect(findVisibleText('공고를 비공개로 바꿀까요?'), findsNothing, reason: '이미 비공개 — 확인 불필요');
    final u = w.updates!;
    expect(u['publishMode'], 'draft');
    expect(u['isPublished'], isFalse);
    expect(u.containsKey('workDetails'), isFalse);
  });

  testWidgets('S1 단기 공개 — 설명만 바꿔 저장 → 공개 유지 payload', (t) async {
    final w = _Wire()..install();
    await _open(t, _flex());
    expect(_optionSelected(t, '즉시 공개'), isTrue);
    await _editDescription(t);
    await _save(t);
    _log('S1', w);
    final u = w.updates!;
    expect(u['description'], _desc1);
    expect(u['isPublished'], isTrue);
    expect(u['publishMode'], 'immediate');
    expect(u.containsKey('status'), isFalse);
  });
}
