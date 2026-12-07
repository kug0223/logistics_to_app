// [R6-T2 · 2026-12-04] 판정 적용(T2 앱 쪽) 확인 조건 — CLEANUP_4a_judgment_1 J15 · J16 · J18 · J27-D10 · J32 · J14.
//
//   J15 리뷰 Rules 거부 뒤 자격 보류 진단: 성공 true / 성공 false(없음 포함) / 읽기 실패 = 세 결과 · 실패를 보류로 위조 0.
//   J16 deadline-exceeded: 거래 안 명시 기한 사유만 '기한 지남' · 그 밖(전송 시간 초과)은 결과 모름.
//   J18 unauthenticated 는 로그인 안내 — 사후 자격 진단을 부르지 않는다. permission-denied 만 진단.
//   J27-D10 리뷰 기한 = 말일(KST)+14일의 끝 instant(기기 시간대 무관).
//   J32 일정 카드 노쇼·결근 배지 문구·색 = 근태 상태 표.
//   쓰기(리뷰 저장)는 이 파일에서 하지 않는다 — 판정 함수만 부른다(reviewId 는 호출부에서 항상 null).
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_core/firebase_core.dart' show FirebaseException;
import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/models/core/attendance_model.dart';
import 'package:ALfit/models/ui/admin_home_board.dart';
import 'package:ALfit/presentation/presentation.dart';
import 'package:ALfit/services/monthly_review_service.dart';
import 'package:ALfit/theme/app_colors.dart';
import 'package:ALfit/utils/approve_review_error_message.dart';

FirebaseException _fx(String code, [String? message]) =>
    FirebaseException(plugin: 'cloud_firestore', code: code, message: message);

void main() {
  group('J15 자격 보류 진단 — 세 결과', () {
    test('J15-1 보류 필드 있음 → suspended', () async {
      expect(await MonthlyReviewService.checkEligibilitySuspension(() async => {'eligibilitySuspendedAt': 1}),
          ReviewSuspensionCheck.suspended);
    });
    test('J15-2 보류 필드 없음 · 요청 문서 없음 → notSuspended', () async {
      expect(await MonthlyReviewService.checkEligibilitySuspension(() async => {'adminStatus': 'pending'}),
          ReviewSuspensionCheck.notSuspended);
      expect(await MonthlyReviewService.checkEligibilitySuspension(() async => null), ReviewSuspensionCheck.notSuspended);
    });
    test('J15-3 읽기 실패(denied·timeout·shape) → unknown — 보류 아님으로 접지 않고 보류로 위조하지도 않는다', () async {
      for (final err in <Object>[_fx('permission-denied'), _fx('unavailable'), const FormatException('shape')]) {
        expect(await MonthlyReviewService.checkEligibilitySuspension(() async => throw err), ReviewSuspensionCheck.unknown,
            reason: '$err');
      }
    });
  });

  group('J15·J16·J18 리뷰 저장 거절 문구(두 작성 경로 공통)', () {
    Future<(String, int)> msg(FirebaseException e, ReviewSuspensionCheck diag) async {
      var calls = 0;
      final m = await MonthlyReviewService.rejectedWriteMessage(e, () async {
        calls++;
        return diag;
      });
      return (m, calls);
    }

    test('J16-1 거래 안 명시 기한 사유 → 기한 지남 · 전송 시간 초과 → 결과 모름(같은 코드라도 합치지 않음)', () async {
      expect((await msg(_fx('deadline-exceeded', 'review_request_expired'), ReviewSuspensionCheck.notSuspended)).$1,
          '리뷰 작성 기한이 지났습니다.');
      final t = await msg(_fx('deadline-exceeded', 'Deadline expired before operation could complete.'),
          ReviewSuspensionCheck.notSuspended);
      expect(t.$1, MonthlyReviewService.reviewOutcomeUnknownMessage);
      expect(t.$2, 0);
    });
    test('J16-2 처리 후 응답 손실(unavailable · aborted · internal) → 결과 모름 · 진단 0', () async {
      for (final c in ['unavailable', 'aborted', 'internal']) {
        final r = await msg(_fx(c), ReviewSuspensionCheck.notSuspended);
        expect(r.$1, MonthlyReviewService.reviewOutcomeUnknownMessage, reason: c);
        expect(r.$2, 0, reason: c);
      }
    });
    test('J18-1 unauthenticated → 로그인 안내 · 사후 자격 진단을 부르지 않는다', () async {
      final r = await msg(_fx('unauthenticated'), ReviewSuspensionCheck.suspended);
      expect(r.$1, MonthlyReviewService.reviewLoginRequiredMessage);
      expect(r.$2, 0, reason: '인증 실패에 진단을 넓히지 않는다');
    });
    test('J15-4 permission-denied → 진단 1회: 보류면 보류 안내 · 확인 못 함이면 확인불가 · 보류 아님이면 일반 실패', () async {
      final a = await msg(_fx('permission-denied'), ReviewSuspensionCheck.suspended);
      expect(a, (MonthlyReviewService.eligibilitySuspendedMessage, 1));
      final b = await msg(_fx('permission-denied'), ReviewSuspensionCheck.unknown);
      expect(b, (MonthlyReviewService.reviewDeniedUncheckedMessage, 1));
      expect(b.$1, isNot(MonthlyReviewService.eligibilitySuspendedMessage), reason: '읽기 실패를 보류로 위조 0');
      final c = await msg(_fx('permission-denied'), ReviewSuspensionCheck.notSuspended);
      expect(c, ('리뷰 작성에 실패했습니다.', 1));
    });
    test('J15-5 거래 안 보류 선행 검사(failed-precondition) → 보류 안내 · 진단 0', () async {
      final r = await msg(_fx('failed-precondition', 'review_eligibility_suspended'), ReviewSuspensionCheck.unknown);
      expect(r, (MonthlyReviewService.eligibilitySuspendedMessage, 0));
    });
  });

  group('J27-D10 리뷰 작성 기한(KST)', () {
    test('D10-1 말일 + 14일의 끝 = 다음 달 15일 KST 00:00(= 전날 15:00Z)', () {
      expect(MonthlyReviewService.reviewWindowDeadline(2026, 1), DateTime.utc(2026, 2, 14, 15));
      expect(MonthlyReviewService.reviewWindowDeadline(2026, 2), DateTime.utc(2026, 3, 14, 15));
      expect(MonthlyReviewService.reviewWindowDeadline(2028, 2), DateTime.utc(2028, 3, 14, 15), reason: '윤년 2월');
      expect(MonthlyReviewService.reviewWindowDeadline(2026, 12), DateTime.utc(2027, 1, 14, 15), reason: '연말');
    });
    test('D10-2 기기 시간대와 무관(UTC 성분만으로 계산) — 결과는 UTC instant', () {
      final d = MonthlyReviewService.reviewWindowDeadline(2026, 11);
      expect(d.isUtc, isTrue);
      expect(d, DateTime.utc(2026, 12, 14, 15));
    });
  });

  group('J18 확정 오류 문구', () {
    FirebaseFunctionsException fx(String code) => FirebaseFunctionsException(code: code, message: 'x');
    test('J18-2 permission-denied = 권한 없음 · unauthenticated = 로그인 안내(권한 없음으로 단정 0)', () {
      expect(ApproveReviewError.of(fx('permission-denied'), canSetUp: true).message, '이 사업장의 공고 관리 권한이 없습니다.');
      final u = ApproveReviewError.of(fx('unauthenticated'), canSetUp: true);
      expect(u.message, ApproveReviewError.loginRequiredText);
      expect(u.reload, isFalse);
    });
  });

  group('J32 일정 카드 근태 결말 배지 = 상태 표', () {
    test('J32-1 노쇼·결근 = 근태 표 error 짝(errorDark/errorBg) · 문구 표 그대로', () {
      for (final (s, label) in [(AttendanceModel.statusNoShow, '노쇼'), (AttendanceModel.statusAbsent, '결근')]) {
        final p = StatusPresentations.ofAttendance(s);
        expect(p.label, label);
        expect(p.tone.colors.fg, AppColors.errorDark);
        expect(p.tone.colors.bg, AppColors.errorBg);
      }
    });
  });

  group('J28·J29 관리자 홈 보드 날짜·시각 파서 = 공통 장치', () {
    test('J28 불법 날짜·비정규형은 null · 윤일·월말 유지', () {
      for (final bad in ['2026-02-30', '2026-13-01', '2026-1-5', '2026-00-10', '2026-12-3x', '']) {
        expect(homeCivilDayOfYmd(bad), isNull, reason: bad);
      }
      expect(homeCivilDayOfYmd('2028-02-29'), DateTime.utc(2028, 2, 29));
      expect(homeCivilDayOfYmd('2026-12-31'), DateTime.utc(2026, 12, 31));
    });
    test('J29 시작 00:00–23:59 · 종료만 24:00 · 24:01·분60·시25 null · 레거시 :ss 호환', () {
      expect(homeParseMinutes('00:00'), 0);
      expect(homeParseMinutes('23:59'), 1439);
      expect(homeParseMinutes('24:00'), isNull, reason: '시작 24:00 거절');
      expect(homeParseMinutes('24:00', end: true), 1440);
      for (final bad in ['24:01', '24:59', '10:60', '25:00']) {
        expect(homeParseMinutes(bad, end: true), isNull, reason: bad);
      }
      expect(homeParseMinutes('09:30:00'), 570);
    });
    test('J29 야간 규칙 유지 — 23:00→02:00 = 3시간 · 09:00→24:00 = 15시간 · 같은 시각 = invalid([B5 · 옛 24시간])', () {
      final day = DateTime.utc(2026, 12, 4);
      Duration? len(String a, String b) {
        final sp = homeSpanFromMinutes(day, homeParseMinutes(a)!, homeParseMinutes(b, end: true)!);
        return sp?.end.difference(sp.start);
      }
      expect(len('23:00', '02:00'), const Duration(hours: 3));
      expect(len('09:00', '24:00'), const Duration(hours: 15));
      expect(len('08:00', '08:00'), isNull);
      expect(len('00:00', '24:00'), const Duration(hours: 24), reason: '0 ≠ 1440 — invalid 아님');
    });
  });
}
