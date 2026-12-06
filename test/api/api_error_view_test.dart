// [A4 ERR · 2026-12-03] 읽기 실패 표시 — 빈 목록과 오류가 다른 화면 · 종류별 문구·아이콘·다시 시도.
import 'package:ALfit/api/alfit_api.dart';
import 'package:ALfit/widgets/common/app_empty_state.dart';
import 'package:ALfit/widgets/common/loading_widget.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _denied = ApiError(kind: ApiErrorKind.denied, code: 'permission-denied');
const _notFound = ApiError.notFound();
const _transient = ApiError(kind: ApiErrorKind.transient, code: 'unavailable', outcomeUnknown: true);
const _offline = ApiError(kind: ApiErrorKind.transient, code: 'offline');
const _invalid = ApiError(kind: ApiErrorKind.invalid, code: 'failed-precondition', serverMessage: '이미 마감된 공고예요');
const _unexpected = ApiError(kind: ApiErrorKind.unexpected, code: 'internal', outcomeUnknown: true);
const _session = ApiError(kind: ApiErrorKind.sessionChanged, code: 'session');

Widget _wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

/// 공통 빈 상태는 낱말 단위 줄바꿈 글자를 끼워 그린다 — 원문은 semanticsLabel 에 있다.
Finder _label(String s) => find.byWidgetPredicate((w) => w is Text && (w.semanticsLabel ?? w.data) == s);
Finder _labelContaining(String s) =>
    find.byWidgetPredicate((w) => w is Text && (w.semanticsLabel ?? w.data ?? '').contains(s));

Widget _view(ApiResult<List<String>>? r, {VoidCallback? onRetry}) => _wrap(ApiResultView<List<String>>(
      result: r,
      subject: '근무 일정',
      onRetry: onRetry,
      isEmpty: (v) => v.isEmpty,
      empty: const AppEmptyState(key: ValueKey('empty'), icon: Icons.event_busy_outlined, title: '근무 일정이 없어요'),
      builder: (_, v) => Column(key: const ValueKey('data'), children: [for (final s in v) Text(s)]),
    ));

void main() {
  group('[A4-V1] 네 상태가 서로 다른 화면', () {
    testWidgets('불러오는 중 → LoadingWidget', (t) async {
      await t.pumpWidget(_view(null));
      expect(find.byType(LoadingWidget), findsOneWidget);
    });

    testWidgets('빈 결과 → 빈 상태(다시 시도 없음 · 오류 문구 없음)', (t) async {
      await t.pumpWidget(_view(const ApiResult.ok(<String>[])));
      expect(find.byKey(const ValueKey('empty')), findsOneWidget);
      expect(_label('근무 일정이 없어요'), findsOneWidget);
      expect(find.byKey(const ValueKey('api-error-retry')), findsNothing);
      expect(_labelContaining('불러오지 못했어요'), findsNothing);
    });

    testWidgets('일시 실패 → 오류 화면(빈 상태 아님) · 다시 시도 누르면 onRetry', (t) async {
      var retried = 0;
      await t.pumpWidget(_view(const ApiResult.failure(_transient), onRetry: () => retried++));
      expect(find.byKey(const ValueKey('empty')), findsNothing);
      expect(find.byKey(const ValueKey('api-error-transient')), findsOneWidget);
      expect(_label('근무 일정을 불러오지 못했어요'), findsOneWidget);
      expect(find.byIcon(Icons.cloud_off_outlined), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('api-error-retry')));
      expect(retried, 1);
    });

    testWidgets('내용 → builder', (t) async {
      await t.pumpWidget(_view(const ApiResult.ok(['a', 'b'])));
      expect(find.byKey(const ValueKey('data')), findsOneWidget);
      expect(_label('b'), findsOneWidget);
    });
  });

  group('[A4-V2] 종류별 표시', () {
    Future<void> show(WidgetTester t, ApiError e) =>
        t.pumpWidget(_wrap(ApiErrorView(error: e, subject: '지원 현황', onRetry: () {})));

    testWidgets('권한 없음 — 자물쇠 · 다시 시도 없음', (t) async {
      await show(t, _denied);
      expect(_label('지원 현황을 볼 수 있는 권한이 없어요'), findsOneWidget);
      expect(find.byIcon(Icons.lock_outline), findsOneWidget);
      expect(find.byKey(const ValueKey('api-error-retry')), findsNothing);
    });

    testWidgets('없음 — 찾기 아이콘 · 다시 시도 없음', (t) async {
      await show(t, _notFound);
      expect(_label('지원 현황이 없어요'), findsOneWidget);
      expect(_label('삭제됐거나 바뀌었을 수 있어요'), findsOneWidget);
      expect(find.byIcon(Icons.search_off), findsOneWidget);
      expect(find.byKey(const ValueKey('api-error-retry')), findsNothing);
    });

    testWidgets('오프라인 — 연결 안내 · 다시 시도', (t) async {
      await show(t, _offline);
      expect(_label('인터넷 연결을 확인해 주세요'), findsOneWidget);
      expect(find.byIcon(Icons.wifi_off), findsOneWidget);
      expect(find.byKey(const ValueKey('api-error-retry')), findsOneWidget);
    });

    testWidgets('입력 거절 — 서버가 준 사용자 문장 · 다시 시도 없음', (t) async {
      await show(t, _invalid);
      expect(_label('요청을 처리하지 못했어요'), findsOneWidget);
      expect(_label('이미 마감된 공고예요'), findsOneWidget);
      expect(find.byKey(const ValueKey('api-error-retry')), findsNothing);
    });

    testWidgets('예상 밖 — 오류 아이콘 · 다시 시도', (t) async {
      await show(t, _unexpected);
      expect(find.byIcon(Icons.error_outline), findsOneWidget);
      expect(find.byKey(const ValueKey('api-error-retry')), findsOneWidget);
    });

    testWidgets('세션 바뀜 — 아무것도 그리지 않음', (t) async {
      await show(t, _session);
      expect(find.byType(AppEmptyState), findsNothing);
    });

    testWidgets('onRetry 가 없으면 일시 실패여도 버튼 없음', (t) async {
      await t.pumpWidget(_wrap(const ApiErrorView(error: _transient)));
      expect(find.byKey(const ValueKey('api-error-retry')), findsNothing);
      expect(_label('불러오지 못했어요'), findsOneWidget);
    });
  });

  group('[A4-V3] 문구', () {
    test('조사 — 받침에 따라 을/를 · 이/가', () {
      expect(ApiErrorCopy.withObject('근무 일정'), '근무 일정을');
      expect(ApiErrorCopy.withObject('정보'), '정보를');
      expect(ApiErrorCopy.withObject('알림'), '알림을');
      expect(ApiErrorCopy.withSubject('공고'), '공고가');
      expect(ApiErrorCopy.withSubject('근무 기록'), '근무 기록이');
      expect(ApiErrorCopy.withObject('PDF'), 'PDF를');
    });

    test('토스트 — 결과 모름은 실패로 단정하지 않는다', () {
      expect(ApiErrorCopy.toast(_transient, action: '확정'), '확정 결과를 확인하지 못했어요 · 목록에서 상태를 확인해 주세요');
      expect(ApiErrorCopy.toast(_denied, action: '저장'), '저장 권한이 없어요');
      expect(ApiErrorCopy.toast(_offline, action: '저장'), '인터넷 연결을 확인해 주세요');
      expect(ApiErrorCopy.toast(_invalid, action: '저장'), '이미 마감된 공고예요');
      expect(ApiErrorCopy.toast(const ApiError(kind: ApiErrorKind.transient, code: 'resource-exhausted', serverMessage: '1분 후 다시 시도해주세요.'), action: '발송'),
          '1분 후 다시 시도해주세요.');
    });

    test('토스트 — 권한 거절도 서버가 적은 이유가 있으면 그 안내(Codex R4)', () {
      expect(apiErrorOf(code: 'permission-denied', message: '퇴직 처리된 근무는 출근할 수 없어요.').serverMessage, isNotNull);
      expect(ApiErrorCopy.toast(apiErrorOf(code: 'permission-denied', message: '퇴직 처리된 근무는 출근할 수 없어요.'), action: '출근'),
          '퇴직 처리된 근무는 출근할 수 없어요.');
      // 사용자용이 아닌 문장(규칙 거절 영문 등)은 거른다 → 일반 안내
      expect(ApiErrorCopy.toast(apiErrorOf(code: 'permission-denied', message: 'Missing or insufficient permissions.'), action: '출근'),
          '출근 권한이 없어요');
    });

    test('모든 종류에 문구·아이콘이 있다(세션 바뀜 제외 빈 문구 0)', () {
      for (final k in ApiErrorKind.values) {
        final e = ApiError(kind: k, code: 'x');
        if (k == ApiErrorKind.sessionChanged) continue;
        expect(ApiErrorCopy.title(e), isNotEmpty, reason: k.name);
        expect(ApiErrorCopy.subtitle(e), isNotEmpty, reason: k.name);
        expect(ApiErrorCopy.toast(e, action: '저장'), isNotEmpty, reason: k.name);
        expect(ApiErrorCopy.icon(e), isNotNull);
      }
    });
  });
}
