// [12-07 P6 · DEVICE5 판정 §3] 서명 완료 계약의 연결 근무 취소 보조 표시 — 순수 계산.
//   계약 배지('계약 완료')는 그대로 · 전부 취소='근무 취소' · 일부='일부 근무 취소' · 확인 실패 = 표시 생략(합성 0).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/models/core/application_model.dart';
import 'package:ALfit/models/core/employment_contract_model.dart';
import 'package:ALfit/screens/user/contract_work_cancel_summary.dart';

const _uid = 'u1';

EmploymentContractModel _contract({
  ContractStatus status = ContractStatus.completed,
  String applicationId = 'a1',
  List<String> applicationIds = const [],
  List<String> slotAppIds = const [],
}) =>
    EmploymentContractModel(
      id: 'c1',
      applicationId: applicationId,
      businessId: 'biz1',
      workerId: _uid,
      isLongTerm: false,
      toId: 'to1',
      workDetailId: 'wd1',
      applicationIds: applicationIds,
      slots: [
        for (final id in slotAppIds)
          ContractSlot(applicationId: id, workDate: '2026-12-09', startTime: '10:00', endTime: '11:00', wage: 12000, wageType: 'hourly'),
      ],
      status: status,
      snapshot: ContractSnapshot(
          businessName: 'QA 사업장', businessNumber: '000-00-00000', businessAddress: '서울',
          ownerName: '사업주', workerName: '지원자', workType: 'QA 분류', workPlace: '서울', isLongTerm: false,
          contractStart: '2026-12-09', contractEnd: '2026-12-09', workDays: const [], startTime: '10:00', endTime: '11:00',
          breakMinutes: 0, wage: 12000, wageType: 'hourly', paymentMethod: '계좌이체', wagePaymentDay: 10, taxDeductionType: 'none'),
      createdAt: DateTime(2026, 12, 1),
    );

ApplicationModel _app(String id, String status, {String uid = _uid, String? cancelReason, String? resignStatus}) =>
    ApplicationModel(
      id: id, businessId: 'biz1', businessName: 'QA 사업장', toTitle: 'QA', toId: 'to1',
      workDate: DateTime(2026, 12, 9), startTime: '10:00', endTime: '11:00', uid: uid, selectedWorkType: 'QA 분류',
      wage: 12000, wageType: 'hourly', status: status, appliedAt: DateTime(2026, 12, 1),
      cancelReason: cancelReason, resignStatus: resignStatus,
    );

LinkedApplicationRead _ok(ApplicationModel a) => (app: a, failed: false);
const LinkedApplicationRead _fail = (app: null, failed: true);
const LinkedApplicationRead _missing = (app: null, failed: false);

void main() {
  group('연결 지원서 id', () {
    test('applicationId · applicationIds · slots 합쳐 중복·빈 값 제거', () {
      final c = _contract(applicationId: 'a1', applicationIds: ['a1', 'a2', ''], slotAppIds: ['a2', 'a3']);
      expect(contractLinkedApplicationIds(c), ['a1', 'a2', 'a3']);
    });
  });

  group('요약', () {
    test('단건 취소 → 전부(근무 취소)', () {
      final s = summarizeContractWorkCancel(_contract(), {'a1': _ok(_app('a1', AppStatus.canceled, cancelReason: 'ADMIN_CANCELED'))}, workerUid: _uid);
      expect(s, ContractWorkCancelSummary.all);
      expect(contractWorkCancelLabel(s), '근무 취소');
    });

    test('다건 혼합 → 일부 근무 취소', () {
      final c = _contract(applicationIds: ['a1', 'a2']);
      final s = summarizeContractWorkCancel(c, {
        'a1': _ok(_app('a1', AppStatus.confirmed)),
        'a2': _ok(_app('a2', AppStatus.autoCanceled, cancelReason: 'AUTO_EXPIRED')),
      }, workerUid: _uid);
      expect(s, ContractWorkCancelSummary.partial);
      expect(contractWorkCancelLabel(s), '일부 근무 취소');
    });

    test('다건 전부 취소 → 근무 취소', () {
      final c = _contract(applicationIds: ['a1', 'a2']);
      final s = summarizeContractWorkCancel(c, {
        'a1': _ok(_app('a1', AppStatus.canceled, cancelReason: 'USER_CANCELED')),
        'a2': _ok(_app('a2', AppStatus.canceled, cancelReason: 'SAME_DAY_CANCEL')),
      }, workerUid: _uid);
      expect(s, ContractWorkCancelSummary.all);
    });

    test('취소 없음 → 표시 없음', () {
      final s = summarizeContractWorkCancel(_contract(), {'a1': _ok(_app('a1', AppStatus.confirmed))}, workerUid: _uid);
      expect(s, ContractWorkCancelSummary.none);
      expect(contractWorkCancelLabel(s), isNull);
    });

    test('하나라도 조회 실패 → 모름(표시 생략) — 나머지가 취소여도 합성하지 않는다', () {
      final c = _contract(applicationIds: ['a1', 'a2']);
      final s = summarizeContractWorkCancel(c, {
        'a1': _ok(_app('a1', AppStatus.canceled)),
        'a2': _fail,
      }, workerUid: _uid);
      expect(s, ContractWorkCancelSummary.unknown);
      expect(contractWorkCancelLabel(s), isNull);
    });

    test('아직 안 읽음 · 문서 없음 · 다른 사람 문서 → 모름', () {
      expect(summarizeContractWorkCancel(_contract(), const {}, workerUid: _uid), ContractWorkCancelSummary.unknown);
      expect(summarizeContractWorkCancel(_contract(), {'a1': _missing}, workerUid: _uid), ContractWorkCancelSummary.unknown);
      expect(
          summarizeContractWorkCancel(_contract(), {'a1': _ok(_app('a1', AppStatus.canceled, uid: 'other'))}, workerUid: _uid),
          ContractWorkCancelSummary.unknown);
    });

    test('서명 완료가 아닌 계약은 대상 아님', () {
      for (final st in [ContractStatus.pendingWorker, ContractStatus.pendingEmployer, ContractStatus.voided]) {
        final s = summarizeContractWorkCancel(_contract(status: st), {'a1': _ok(_app('a1', AppStatus.canceled))}, workerUid: _uid);
        expect(s, ContractWorkCancelSummary.none, reason: '$st');
      }
    });

    test('퇴사·해지·다른 업무로 변경은 취소가 아니다', () {
      for (final a in [
        _app('a1', AppStatus.canceled, resignStatus: AppStatus.approved),
        _app('a1', AppStatus.autoCanceled, cancelReason: 'RESIGNATION_EFFECTIVE'),
        _app('a1', AppStatus.autoCanceled, cancelReason: 'TERMINATION_EFFECTIVE'),
        _app('a1', AppStatus.autoCanceled, cancelReason: 'REASSIGNMENT_ACCEPTED'),
        _app('a1', AppStatus.autoCanceled, cancelReason: 'CONFIRMED_REASSIGNMENT_ACCEPTED'),
      ]) {
        expect(summarizeContractWorkCancel(_contract(), {'a1': _ok(a)}, workerUid: _uid), ContractWorkCancelSummary.none,
            reason: '${a.status}/${a.cancelReason}/${a.resignStatus}');
      }
    });
  });

  group('화면 연결(소스 가드)', () {
    final src = File('lib/screens/user/user_contracts_screen.dart').readAsStringSync();
    test('계약 상태 배지는 그대로 계약 표에서 · 보조 배지는 지원 표의 취소 색(새 색 0)', () {
      expect(src.contains('StatusPresentations.ofContract(status, audience: StatusAudience.worker)'), isTrue);
      expect(src.contains('StatusPresentations.ofApplication(AppStatus.canceled, audience: StatusAudience.worker)'), isTrue);
    });
    test('연결 지원서는 본인 문서 단건 읽기(getApplicationOnce)로 · 실패는 failed 로 남긴다', () {
      expect(src.contains('FirestoreService().getApplicationOnce'), isTrue);
      expect(src.contains('(app: null, failed: true)'), isTrue);
      expect(src.contains('summarizeContractWorkCancel(c, _linkedApps, workerUid: uid)'), isTrue);
    });
  });
}
