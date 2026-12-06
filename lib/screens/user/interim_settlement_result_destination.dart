import 'package:flutter/material.dart';

import '../../time/time.dart';
import '../../utils/format_helper.dart';
import 'dialogs/my_requests_dialog.dart';
import 'income_detail_screen.dart';
import 'my_applications_screen.dart';

/// [U2 · 판정302 §3 · 12-05] 근로자 중간정산 결과 알림의 목적지 — 알림함 탭과 푸시가 같은 판정을 쓴다.
///
///   예전엔 승인·거절·완료가 모두 내 일정(정산 정보 없음)으로 갔다.
///   · 승인(이체 대기)  → 내 요청 — '승인됨 · 이체 대기' 카드가 있다.
///   · 거절            → 내 지원 — 장기 카드에서 다시 요청할 수 있다(사유는 알림 본문).
///   · 완료(이체 완료)  → 이번 달 수입 현황 — 받은 금액이 보인다.
///   알 수 없는 type 은 내 지원(정산을 시작한 곳).
enum InterimSettlementResultDestination { myRequests, myApplications, income }

InterimSettlementResultDestination interimSettlementResultDestinationOf(String? type) => switch (type) {
      'interimSettlementApproved' => InterimSettlementResultDestination.myRequests,
      'interimSettlementRejected' => InterimSettlementResultDestination.myApplications,
      'interimSettlementCompleted' || 'wageTransferred' => InterimSettlementResultDestination.income,
      _ => InterimSettlementResultDestination.myApplications,
    };

/// 목적지 열기. [push] 는 라우트를 쌓는 방법(알림함 = Navigator.push · 푸시 = 중복 방지 push)을 받는다.
Future<void> openInterimSettlementResult(
  BuildContext context, {
  required String? type,
  required String? uid,
  required Future<void> Function(WidgetBuilder builder, String destinationKey) push,
}) async {
  switch (interimSettlementResultDestinationOf(type)) {
    case InterimSettlementResultDestination.myRequests:
      if (uid != null) {
        await MyRequestsDialog.show(context, applicantUid: uid);
        return;
      }
      await push((_) => const MyApplicationsScreen(), 'my_applications');
    case InterimSettlementResultDestination.myApplications:
      await push((_) => const MyApplicationsScreen(), 'my_applications');
    case InterimSettlementResultDestination.income:
      final k = FormatHelper.toKstDate(AppClock.now());
      await push((_) => IncomeDetailScreen(initialYear: k.year, initialMonth: k.month), 'income_detail');
  }
}
