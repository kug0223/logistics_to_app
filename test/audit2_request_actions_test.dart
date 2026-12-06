// [12-06 감사2] 근무 중 요청 영역 — 공용 실패 안내 · 중간정산 기간 KST.
//   RA-1 결과 모름(시간 초과·연결 끊김)은 '실패'로 단정하지 않는다
//   RA-2 결과를 아는 서버 거절은 보여도 되는 서버 문구 · 영문 섞인 문구는 기본 안내
//   RA-3 연결 계약 확인 미완료는 다시 시도 안내
//   RA-4 다시 읽기 대상 = 결과 모름 + 상태가 바뀐 거절(failed-precondition·already-exists·not-found) · 권한 거절은 아님
//   RA-5 중간정산 기간 글자는 KST 달력일(근무일 = KST 자정 instant · 기기 시간대 무관)
//   RA-6 잠긴 근무일 거절 코드 = ApiReason 등록 값
//   RA-7 근무 변경 수락·거절의 시간 초과·연결 끊김 = 결과 모름(실패라고 말하지 않음)
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/api/api_reason.dart';
import 'package:ALfit/models/core/interim_settlement_request_model.dart';
import 'package:ALfit/utils/server_reject_codes.dart';
import 'package:ALfit/services/confirmed_reassignment_service.dart';

FirebaseFunctionsException _fx(String code, {String? message, Object? details}) =>
    FirebaseFunctionsException(code: code, message: message ?? '', details: details);

void main() {
  test('RA-1 결과 모름', () {
    for (final c in ['deadline-exceeded', 'unavailable', 'internal']) {
      expect(requestActionErrorMessage(_fx(c), action: '퇴사 승인'), '퇴사 승인 결과를 확인하지 못했어요 · 목록을 다시 열어 상태를 확인해 주세요');
    }
  });

  test('RA-2 서버 거절 문구', () {
    expect(requestActionErrorMessage(_fx('failed-precondition', message: '이미 처리된 요청입니다.'), action: '요청 승인'),
        '이미 처리된 요청입니다.');
    expect(requestActionErrorMessage(_fx('failed-precondition', message: 'resignStatus PENDING 아님'), action: '퇴사 승인'),
        '퇴사 승인하지 못했어요 · 잠시 뒤 다시 시도해 주세요');
  });

  test('RA-3 연결 계약 확인 미완료', () {
    expect(
        requestActionErrorMessage(
            _fx('failed-precondition', message: 'x', details: {'code': ServerRejectCode.contractScanTruncated}),
            action: '계약해지 요청'),
        contractScanTruncatedMessage);
  });

  test('RA-4 다시 읽기 대상', () {
    expect(requestActionNeedsReload(_fx('failed-precondition')), isTrue);
    expect(requestActionNeedsReload(_fx('already-exists')), isTrue);
    expect(requestActionNeedsReload(_fx('not-found')), isTrue);
    expect(requestActionNeedsReload(_fx('deadline-exceeded')), isTrue);
    expect(requestActionNeedsReload(_fx('permission-denied')), isFalse);
    expect(requestActionNeedsReload(_fx('invalid-argument')), isFalse);
  });

  test('RA-5 중간정산 기간 = KST 달력일', () {
    // 12/3 KST 자정 = 12/2 15:00 UTC. 기기 시간대가 UTC 여도 12/3 으로 읽혀야 한다.
    final s = DateTime.utc(2026, 12, 2, 15);
    final e = DateTime.utc(2026, 12, 4, 15);
    final m = InterimSettlementRequestModel(
      id: 'r', applicationId: 'a', businessId: 'b', businessName: '', workerId: 'w', workerName: '',
      periodStart: s, periodEnd: e, attendanceIds: const ['t'], requestedAmount: 1, netAmount: 1,
      status: InterimSettlementRequestModel.statusPending, createdAt: s,
    );
    expect(m.periodLabel, '12/3 ~ 12/5');
  });

  test('RA-7 근무 변경 수락·거절 — 시간 초과·연결 끊김은 결과 모름', () {
    for (final c in ['deadline-exceeded', 'unavailable', 'internal', 'unknown']) {
      expect(ConfirmedReassignmentService.isOutcomeUnknown(_fx(c)), isTrue, reason: c);
    }
    for (final c in ['failed-precondition', 'permission-denied', 'not-found']) {
      expect(ConfirmedReassignmentService.isOutcomeUnknown(_fx(c)), isFalse, reason: c);
    }
    expect(ReassignAcceptResult.values, contains(ReassignAcceptResult.unknown));
  });

  test('RA-6 잠긴 근무일 코드', () {
    expect(ServerRejectCode.interimAlreadyLocked, 'INTERIM_ALREADY_LOCKED');
    expect(ApiReason.all, contains(ServerRejectCode.interimAlreadyLocked));
  });
}


