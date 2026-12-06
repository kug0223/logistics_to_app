import 'package:flutter/material.dart';

import '../../api/api_result.dart';
import '../../theme/app_colors.dart';
import '../../utils/responsive_helper.dart';
import 'app_empty_state.dart';
import 'loading_widget.dart';

// ═══════════════════════════════════════════════════════════
// [A4 ERR · 2026-12-03] 읽기 실패 화면 표시 — '없음(0건)'과 '못 읽음'을 다른 화면으로
// ═══════════════════════════════════════════════════════════
//
//   · 문구는 [ApiErrorCopy] 한 곳(짧게 · 해요체 · 예외 문자열 0). 화면은 무엇을 못 읽었는지([subject])만 준다.
//   · 모양은 공통 빈 상태(AppEmptyState) 그대로 — 아이콘·버튼으로 빈 상태와 구분한다:
//       빈 상태: 화면이 고른 아이콘(회색) · 다시 시도 없음
//       오류:    종류별 아이콘 · 일시/예상 밖이면 '다시 시도'(기존 화면들의 TextButton.icon 꼴)
//   · 세션이 바뀌어 버린 응답(sessionChanged)은 아무것도 그리지 않는다(새 세션이 다시 읽는다).

/// 실패 종류별 문구·아이콘 — 화면·토스트가 같은 말을 쓰도록.
abstract final class ApiErrorCopy {
  static const String retryLabel = '다시 시도';

  /// 제목. [subject] = 못 읽은 것('근무 일정' · '지원 현황' …) — 없으면 일반 문장.
  static String title(ApiError e, {String? subject}) => switch (e.kind) {
        ApiErrorKind.denied => subject == null ? '볼 수 있는 권한이 없어요' : '${withObject(subject)} 볼 수 있는 권한이 없어요',
        ApiErrorKind.notFound => subject == null ? '찾을 수 없어요' : '${withSubject(subject)} 없어요',
        ApiErrorKind.transient when e.isOffline => '인터넷 연결을 확인해 주세요',
        ApiErrorKind.invalid => '요청을 처리하지 못했어요',
        ApiErrorKind.transient ||
        ApiErrorKind.unexpected =>
          subject == null ? '불러오지 못했어요' : '${withObject(subject)} 불러오지 못했어요',
        ApiErrorKind.sessionChanged => '',
      };

  /// 부제목 — 다음에 할 일 한 줄. 서버가 보여도 되는 문장을 줬으면 그것을 먼저 쓴다(입력 거절 · 횟수 제한).
  static String subtitle(ApiError e) => switch (e.kind) {
        ApiErrorKind.denied => '권한이 바뀌었을 수 있어요 · 관리자에게 확인해 주세요',
        ApiErrorKind.notFound => '삭제됐거나 바뀌었을 수 있어요',
        ApiErrorKind.transient when e.isOffline => '연결되면 다시 시도해 주세요',
        ApiErrorKind.transient => e.serverMessage ?? '연결이 불안정해요 · 잠시 뒤 다시 시도해 주세요',
        ApiErrorKind.invalid => e.serverMessage ?? '내용을 확인한 뒤 다시 시도해 주세요',
        ApiErrorKind.unexpected => '잠시 뒤 다시 시도해 주세요',
        ApiErrorKind.sessionChanged => '',
      };

  /// 토스트 한 줄(쓰기 실패 등) — [action] = 하려던 일('저장' · '확정').
  static String toast(ApiError e, {required String action}) => switch (e.kind) {
        // [12-06 Codex R4] 서버가 이유를 적어 거절하면(퇴직 후 · 휴무일 등 — 사용자용 한국어 문장만 통과) 그 안내를 쓴다.
        ApiErrorKind.denied => e.serverMessage ?? '$action 권한이 없어요',
        ApiErrorKind.notFound => '대상을 찾을 수 없어 $action하지 못했어요 · 목록을 새로 고쳐 주세요',
        ApiErrorKind.transient when e.isOffline => '인터넷 연결을 확인해 주세요',
        _ when e.outcomeUnknown => '$action 결과를 확인하지 못했어요 · 목록에서 상태를 확인해 주세요',
        ApiErrorKind.transient => e.serverMessage ?? '$action하지 못했어요 · 잠시 뒤 다시 시도해 주세요',
        ApiErrorKind.invalid => e.serverMessage ?? '$action하지 못했어요 · 내용을 확인해 주세요',
        ApiErrorKind.unexpected => '$action하지 못했어요 · 잠시 뒤 다시 시도해 주세요',
        ApiErrorKind.sessionChanged => '',
      };

  static IconData icon(ApiError e) => switch (e.kind) {
        ApiErrorKind.denied => Icons.lock_outline,
        ApiErrorKind.notFound => Icons.search_off,
        ApiErrorKind.transient when e.isOffline => Icons.wifi_off,
        ApiErrorKind.transient => Icons.cloud_off_outlined,
        ApiErrorKind.invalid => Icons.info_outline,
        ApiErrorKind.unexpected || ApiErrorKind.sessionChanged => Icons.error_outline,
      };

  /// 일시·예상 밖만 다시 시도(권한 없음·없음·입력 거절은 다시 해도 같다).
  static bool showsRetry(ApiError e) => e.isRetryable;

  /// 받침에 맞춘 목적격 조사('일정을' · '현황을' · '목록을' · '정보를').
  static String withObject(String noun) => '$noun${_hasFinalConsonant(noun) ? '을' : '를'}';

  /// 받침에 맞춘 주격 조사('공고가' · '근무 기록이').
  static String withSubject(String noun) => '$noun${_hasFinalConsonant(noun) ? '이' : '가'}';

  static bool _hasFinalConsonant(String s) {
    final t = s.trimRight();
    if (t.isEmpty) return false;
    final c = t.codeUnitAt(t.length - 1);
    if (c < 0xAC00 || c > 0xD7A3) return false;
    return (c - 0xAC00) % 28 != 0;
  }
}

/// 읽기 실패 한 화면(목록 자리 · 대화상자 본문). 빈 상태와 같은 틀에 종류별 아이콘·문구·다시 시도.
class ApiErrorView extends StatelessWidget {
  const ApiErrorView({
    super.key,
    required this.error,
    this.subject,
    this.onRetry,
    this.asSliver = false,
    this.topAligned = false,
  });

  final ApiError error;
  final String? subject;

  /// 다시 시도(일시·예상 밖에서만 보인다).
  final VoidCallback? onRetry;
  final bool asSliver;
  final bool topAligned;

  @override
  Widget build(BuildContext context) {
    if (error.isSessionChanged) {
      return asSliver ? const SliverToBoxAdapter(child: SizedBox.shrink()) : const SizedBox.shrink();
    }
    final retry = onRetry;
    final showRetry = retry != null && ApiErrorCopy.showsRetry(error);
    return AppEmptyState(
      key: ValueKey('api-error-${error.kind.name}'),
      icon: ApiErrorCopy.icon(error),
      iconColor: _iconColor(error),
      title: ApiErrorCopy.title(error, subject: subject),
      subtitle: ApiErrorCopy.subtitle(error),
      subtitleColor: AppColors.textSecondary,
      asSliver: asSliver,
      topAligned: topAligned,
      action: showRetry
          ? TextButton.icon(
              key: const ValueKey('api-error-retry'),
              onPressed: retry,
              icon: const Icon(Icons.refresh),
              label: Text(
                ApiErrorCopy.retryLabel,
                style: ResponsiveHelper.bodyStyle(context),
              ),
            )
          : null,
    );
  }

  static Color _iconColor(ApiError e) => switch (e.kind) {
        // 기존 화면의 '불러오지 못함' 꼴(error_outline + AppColors.error)과 같다.
        ApiErrorKind.transient || ApiErrorKind.unexpected => AppColors.error,
        ApiErrorKind.denied ||
        ApiErrorKind.notFound ||
        ApiErrorKind.invalid ||
        ApiErrorKind.sessionChanged =>
          AppColors.grey500,
      };
}

/// 읽기 한 번의 네 상태를 빠짐없이 나눠 그린다 — 불러오는 중 · 오류 · 빈 결과 · 내용.
///   [result] null = 불러오는 중. 오류와 빈 결과는 서로 다른 위젯이 된다(빈 결과는 [empty] · 오류는 [ApiErrorView]).
class ApiResultView<T> extends StatelessWidget {
  const ApiResultView({
    super.key,
    required this.result,
    required this.isEmpty,
    required this.empty,
    required this.builder,
    this.subject,
    this.onRetry,
    this.loading,
  });

  final ApiResult<T>? result;
  final bool Function(T value) isEmpty;
  final Widget empty;
  final Widget Function(BuildContext context, T value) builder;
  final String? subject;
  final VoidCallback? onRetry;
  final Widget? loading;

  @override
  Widget build(BuildContext context) => switch (result) {
        null => loading ?? const LoadingWidget(),
        ApiFailure<T>(:final error) => ApiErrorView(error: error, subject: subject, onRetry: onRetry),
        ApiOk<T>(:final value) when isEmpty(value) => empty,
        ApiOk<T>(:final value) => builder(context, value),
      };
}
