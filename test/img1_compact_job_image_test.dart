// [IMG1 · 판정302 §6] 근로자 일자리 탭 compact 공고 카드 — 왼쪽 정사각 사업장 대표사진(서버 썸네일) · 없음/실패 = 업무유형 아이콘.
//   확인: ① 칸 폭 규칙(72 → 56 → 숨김 · 글자 영역 ≥ 160 × 배율) ② 사진 URL = 공고 스냅샷 하나(원본·다른 사진 0) · 디코드 = 칸 × DPR
//         ③ 없음/실패/불러오는 중 = JobImagePlaceholder ④ 날짜·시간·위치·급여 줄 유지 · 넘침 0(320dp · 큰 글자)
//         ⑤ showBusinessImage 기본 false(다른 compact 사용처 무변경) ⑥ TOModel 필드 읽기(https Storage 만)·toMap 미포함
//         ⑦ 스켈레톤 같은 칸 규칙 · 넘침 0
import 'package:cached_network_image/cached_network_image.dart';
import 'package:firebase_core/firebase_core.dart';
// ignore: depend_on_referenced_packages
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
// ignore: depend_on_referenced_packages
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:provider/provider.dart';

import 'package:ALfit/models/core/to_model.dart';
import 'package:ALfit/models/core/user_model.dart';
import 'package:ALfit/models/core/work_detail_data.dart';
import 'package:ALfit/providers/user_provider.dart';
import 'package:ALfit/theme/app_colors.dart';
import 'package:ALfit/theme/role_theme.dart';
import 'package:ALfit/utils/responsive_helper.dart';
import 'package:ALfit/utils/text_layout.dart';
import 'package:ALfit/widgets/common/skeleton_widget.dart';
import 'package:ALfit/widgets/user/cards/job_image_placeholder.dart';
import 'package:ALfit/widgets/user/cards/user_to_card.dart';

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

class _UserDouble extends UserProvider {
  @override
  UserModel? get currentUser =>
      UserModel(uid: 'u1', username: 'u1', name: '김근로', email: 'u1@alfit.local', role: UserRole.USER, accountStatus: 'active');
}

DateTime _day(int offset) {
  final n = DateTime.now();
  return DateTime(n.year, n.month, n.day).add(Duration(days: offset));
}

const _thumb = 'https://firebasestorage.googleapis.com/v0/b/alfit-89567.firebasestorage.app/o/'
    'businesses%2Fbiz1%2Fpublic%2Fthumb256_abc.jpg?alt=media&token=t-1234567890';
const _wd = WorkDetailData(wdId: 'wdA', workType: '분류', workTypeIcon: 'inventory', wage: 12000, requiredCount: 3,
    startTime: '09:00', endTime: '13:00');

TOModel _to({String? thumb, String title = '물류센터 분류 공고'}) => TOModel(
      id: 'T1', businessId: 'biz1', businessName: '골든패스 테스트 사업장', businessCity: '평택시', type: 'contract',
      title: title, creatorUID: 'admin1', status: TOStatus.active, deadlineType: 'NONE', hoursBeforeStart: 0,
      workDetails: const [_wd], totalRequired: 3, totalConfirmed: 1, totalPending: 0, isPublished: true,
      publishMode: 'immediate', rangeStart: _day(2), rangeEnd: _day(30), createdAt: _day(-3), statusUpdatedAt: _day(-3),
      businessImageThumbnailUrl: thumb,
    );

Future<List<String>> _pumpCard(WidgetTester t, TOModel to, {required double w, required double s, bool show = true,
    double dpr = 1.0}) async {
  final overflows = <String>[];
  final prev = FlutterError.onError;
  FlutterError.onError = (d) {
    final m = d.exceptionAsString();
    if (m.contains('overflowed')) {
      overflows.add(m.split('\n').first);
    } else {
      prev?.call(d);
    }
  };
  addTearDown(() => FlutterError.onError = prev);
  t.view.physicalSize = Size(w * dpr, 800 * dpr);
  t.view.devicePixelRatio = dpr;
  addTearDown(t.view.reset);
  await t.pumpWidget(ChangeNotifierProvider<UserProvider>.value(
    value: _UserDouble(),
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: RoleTheme.workerTheme,
      builder: (ctx, child) => MediaQuery(data: MediaQuery.of(ctx).copyWith(textScaler: TextScaler.linear(s)), child: child!),
      home: Scaffold(
        backgroundColor: AppColors.background,
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: UserTOCard(to: to, myApplications: const [], onApplySuccess: () {}, compact: true, showBusinessImage: show),
        ),
      ),
    ),
  ));
  for (var i = 0; i < 6; i++) {
    await t.pump(const Duration(milliseconds: 50));
  }
  return overflows;
}

Finder _plain(String needle) => find.byWidgetPredicate(
    (w) => w is RichText && TextLayout.plain(w.text.toPlainText(includeSemanticsLabels: false)).contains(needle));

void _mustKeepInfo(WidgetTester t) {
  // 날짜·시간·위치·급여 줄이 그대로 보인다(줄바꿈 표시 문자를 걷어낸 글자로 찾는다).
  expect(_plain('12,000'), findsWidgets, reason: '급여');
  expect(_plain('골든패스'), findsWidgets, reason: '위치·사업장명');
  expect(_plain('09:00'), findsWidgets, reason: '시간');
  expect(_plain('잔여 2명'), findsOneWidget, reason: '모집 현황');
}

/// 명세 문턱(판정302 §6 · REF 4-1 → [D316 §4.2]): 칸 뒤 글자 영역 ≥ 160 × 글자 배율이면 72 → 56 → **72 상단형**
///   (이전의 숨김을 대체 · 크기·간격은 반응형 배율 s). 상단형도 칸은 72·s 정사각이다.
double _specWidth(double avail, double s, double scale) {
  for (final w in [72 * s, 56 * s]) {
    if (avail - w - 10 * s >= 160 * scale) return w;
  }
  return 72 * s;
}

void main() {
  setUpAll(() async {
    FirebasePlatform.instance = _FakeCore();
    await Firebase.initializeApp();
    await initializeDateFormatting('ko_KR', null);
  });

  // (폭, 글자 배율, 고정 기대: 'big' = 72·s · 'any' = 명세 문턱 계산 · 'top' = 72·s 상단형)
  //   [D316 §4.2] 이전 'none'(숨김) 기대를 'top'(72·s 상단형 · 제목부터 아래 전폭)으로 바꿨다 — 사양 변경.
  const cases = [
    (w: 390.0, s: 1.0, pin: 'big'),
    (w: 320.0, s: 1.0, pin: 'big'),
    (w: 360.0, s: 1.3, pin: 'any'),
    (w: 320.0, s: 1.3, pin: 'any'),
    (w: 320.0, s: 2.0, pin: 'top'),
    (w: 390.0, s: 2.0, pin: 'top'),
  ];
  for (final c in cases) {
    for (final withThumb in [true, false]) {
      testWidgets('IMG1-${c.w.toInt()}-${c.s}-${withThumb ? 'thumb' : 'none'} 칸 폭·자리표시·정보 줄 유지·넘침 0', (t) async {
        final ovf = await _pumpCard(t, _to(thumb: withThumb ? _thumb : null), w: c.w, s: c.s);
        final img = find.byType(CompactJobImage);
        final ctx = t.element(find.byType(UserTOCard));
        final rs = ResponsiveHelper.spacing(ctx, 1);
        final scale = MediaQuery.textScalerOf(ctx).scale(14) / 14;
        final lb = find.descendant(of: find.byType(UserTOCard), matching: find.byType(LayoutBuilder)).first;
        final spec = _specWidth(t.getRect(lb).width, rs, scale);
        final want = c.pin == 'any' ? spec : 72 * rs;
        expect(spec, closeTo(want, 0.01), reason: '명세 문턱과 고정 기대 일치(avail=${t.getRect(lb).width})');
        // ignore: avoid_print
        print('IMG1 ${c.w}/${c.s} avail=${t.getRect(lb).width.toStringAsFixed(1)} s=$rs → 칸 ${want.toStringAsFixed(1)}');
        if (c.pin == 'top') {
          // [D316] 상단형 — 사진 칸은 남고 제목은 그 아래 전폭(글자 보호 유지).
          expect(find.byKey(const ValueKey('compact-card-image-top')), findsOneWidget);
        }
        {
          expect(img, findsOneWidget);
          final r = t.getRect(img);
          expect(r.width, closeTo(want, 0.01));
          expect(r.height, closeTo(want, 0.01), reason: '고정 정사각');
          final cni = find.byType(CachedNetworkImage);
          if (withThumb) {
            expect(cni, findsOneWidget);
            final w = t.widget<CachedNetworkImage>(cni);
            expect(w.imageUrl, _thumb, reason: '공고 스냅샷 썸네일만');
            expect(w.memCacheWidth, (want * 1.0).round(), reason: '디코드 = 칸 × DPR');
          } else {
            expect(cni, findsNothing, reason: '사진 없음 = 네트워크 요청 0');
          }
          // 없음 · 불러오는 중 · 실패(시험 환경은 네트워크 0) 모두 업무유형 아이콘 자리표시
          expect(find.descendant(of: img, matching: find.byType(JobImagePlaceholder)), findsOneWidget);
        }
        _mustKeepInfo(t);
        expect(ovf, isEmpty, reason: ovf.join(' | '));
        await t.pumpWidget(const SizedBox.shrink());
      });
    }
  }

  testWidgets('IMG1-DPR3 디코드 크기 = 칸 × 3', (t) async {
    final ovf = await _pumpCard(t, _to(thumb: _thumb), w: 390, s: 1.0, dpr: 3.0);
    final side = t.getRect(find.byType(CompactJobImage)).width;
    expect(t.widget<CachedNetworkImage>(find.byType(CachedNetworkImage)).memCacheWidth, (side * 3).round());
    expect(t.widget<CachedNetworkImage>(find.byType(CachedNetworkImage)).memCacheHeight, (side * 3).round());
    expect(ovf, isEmpty);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('IMG1-2LINE 긴 제목 2줄에서도 넘침 0 · 칸 정사각 유지', (t) async {
    final ovf = await _pumpCard(t, _to(thumb: _thumb, title: '평택 물류센터 야간 분류 상하차 단기 알바 급구 주말 포함 장기 가능'), w: 320, s: 1.0);
    final r = t.getRect(find.byType(CompactJobImage));
    expect(r.width, closeTo(r.height, 0.01));
    expect(ovf, isEmpty, reason: ovf.join(' | '));
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('IMG1-OFF showBusinessImage 기본 false — 다른 compact 사용처 사진 칸 0', (t) async {
    final ovf = await _pumpCard(t, _to(thumb: _thumb), w: 390, s: 1.0, show: false);
    expect(find.byType(CompactJobImage), findsNothing);
    expect(find.byType(CachedNetworkImage), findsNothing);
    _mustKeepInfo(t);
    expect(ovf, isEmpty);
    await t.pumpWidget(const SizedBox.shrink());
  });

  test('IMG1-MODEL 썸네일 URL 읽기 — https Storage 만 · toMap 미포함 · copyWith 유지', () {
    Map<String, dynamic> base(Object? v) => {'businessId': 'b', 'title': 't', 'creatorUID': 'c', 'businessImageThumbnailUrl': v};
    expect(TOModel.fromMap(base(_thumb), 'x').businessImageThumbnailUrl, _thumb);
    for (final bad in ['http://firebasestorage.googleapis.com/v0/b/x/o/a.jpg', 'https://evil.example.com/a.jpg', 123, null, '']) {
      expect(TOModel.fromMap(base(bad), 'x').businessImageThumbnailUrl, isNull, reason: '$bad');
    }
    final m = TOModel.fromMap(base(_thumb), 'x');
    expect(m.toMap().containsKey('businessImageThumbnailUrl'), isFalse, reason: '서버 소유 — 앱이 보내지 않는다');
    expect(m.copyWith(title: 'n').businessImageThumbnailUrl, _thumb);
  });

  // [D316 §4.2] 320·2.0 = 상단형 72·s(이전 숨김 0 기대를 사양 변경으로 갱신).
  for (final c in [(w: 320.0, s: 1.0, want: 72.0), (w: 320.0, s: 2.0, want: 72.0)]) {
    testWidgets('IMG1-SKEL-${c.w.toInt()}-${c.s} 스켈레톤 같은 칸 규칙 · 넘침 0', (t) async {
      final overflows = <String>[];
      final prev = FlutterError.onError;
      FlutterError.onError = (d) {
        if (d.exceptionAsString().contains('overflowed')) {
          overflows.add(d.exceptionAsString().split('\n').first);
        } else {
          prev?.call(d);
        }
      };
      addTearDown(() => FlutterError.onError = prev);
      t.view.physicalSize = Size(c.w, 800);
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.reset);
      await t.pumpWidget(MaterialApp(
        builder: (ctx, child) => MediaQuery(data: MediaQuery.of(ctx).copyWith(textScaler: TextScaler.linear(c.s)), child: child!),
        home: const Scaffold(body: TOListSkeleton(compact: true)),
      ));
      await t.pump(const Duration(milliseconds: 50));
      // 스켈레톤 첫 카드 왼쪽 정사각 상자(폭 = 높이 = 기대 폭) 존재 여부
      // 40dp 이상 정사각 상자 = 사진 칸(하트 22·아이콘 12 상자와 구분)
      final squares = find.byWidgetPredicate((w) => w is Container && w.constraints != null &&
          w.constraints!.maxWidth.isFinite && w.constraints!.maxWidth >= 40 &&
          (w.constraints!.maxWidth - w.constraints!.maxHeight).abs() < 0.01);
      if (c.want > 0) {
        expect(squares, findsWidgets);
        final ctx = t.element(find.byType(TOListSkeleton));
        final side = t.widget<Container>(squares.first).constraints!.maxWidth;
        expect(side, closeTo(72 * ResponsiveHelper.spacing(ctx, 1), 0.01), reason: '카드와 같은 72·s');
      } else {
        expect(squares, findsNothing);
      }
      expect(overflows, isEmpty, reason: overflows.join(' | '));
      await t.pumpWidget(const SizedBox.shrink());
    });
  }
}
