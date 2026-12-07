// [12-06 감사8 F1] 이체 목록(엑셀)·카드 계좌 줄이 서버 이체(callableMarkTransferredBatch)와 같은 판정을 한다.
//   예전 classifyRecord 는 검토·legacy·4필드만 봤다 → 확정 뒤 계좌가 바뀐 건이 옛 계좌로 엑셀에 '포함'되고(은행 송금은 옛 계좌로),
//   승인된 중간정산이 잡은 근무일이 미이체 목록·엑셀·합계에 남아 이중 지급 위험이 있었다.
//   TG-1 중간정산 잠금 → settlementLocked
//   TG-2 근거 버전 없음 → snapshotProvenanceUnknown
//   TG-3 현재 계좌 버전과 다름 → staleSnapshot · 같음 → 포함 · 조회 못 함 → currentAccountUnknown · 판정 안 함(null 맵) → 포함
//   TG-4 서버 판정 순서·화면 연결 구조
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/models/core/attendance_model.dart';
import 'package:ALfit/models/core/wage_detail_model.dart';
import 'package:ALfit/utils/transfer_export_plan.dart';

String? _dec(String s) => s.startsWith('enc:') ? s.substring(4) : null;

AttendanceModel _a({String? lock, int? srcAcc = 3, int? srcBb = 2}) => AttendanceModel(
      id: 'a1', applicationId: 'app', userId: 'u1', businessId: 'b1', businessName: 'B',
      workDate: DateTime(2026, 9, 1), workType: '사무', status: AttendanceModel.statusPresent,
      createdAt: DateTime(2026, 9, 1), wageStatus: 'confirmed', finalWage: 100000,
      wageDetail: WageDetailModel(wageType: 'hourly', baseWage: 10320, totalAmount: 100000, netWage: 100000),
      wageAccountBankName: '국민은행', wageAccountNumberEncrypted: 'enc:110', wageAccountHolder: '김근로',
      wageAccountSnapshotAt: DateTime(2026, 9, 2), wageAccountSnapshotVersion: 1,
      wageAccountSourceBankAccountVersion: srcAcc, wageAccountSourceBankbookDocumentVersion: srcBb,
      activeInterimSettlementId: lock,
    );

TransferExportPlan _plan(AttendanceModel r, Map<String, CurrentAccountVersions>? cur) => buildTransferExportPlan(
    records: [r], names: const {'u1': '김근로'}, decrypt: _dec, formatDate: (d) => '${d.month}/${d.day}',
    currentVersions: cur);

void main() {
  test('TG-1 중간정산 잠금', () {
    final p = _plan(_a(lock: 'isr1'), null);
    expect(p.rows, isEmpty);
    expect(p.blocked.single.reason, TransferBlockReason.settlementLocked);
  });

  test('TG-2 근거 버전 없음', () {
    expect(_plan(_a(srcAcc: null), null).blocked.single.reason, TransferBlockReason.snapshotProvenanceUnknown);
    expect(_plan(_a(srcBb: null), null).blocked.single.reason, TransferBlockReason.snapshotProvenanceUnknown);
  });

  test('TG-3 현재 계좌 버전', () {
    expect(_plan(_a(), {'u1': (account: 4, bankbook: 2)}).blocked.single.reason, TransferBlockReason.staleSnapshot);
    expect(_plan(_a(), {'u1': (account: 3, bankbook: 5)}).blocked.single.reason, TransferBlockReason.staleSnapshot);
    expect(_plan(_a(), {'u1': (account: 3, bankbook: 2)}).rows.length, 1);
    expect(_plan(_a(), const {}).blocked.single.reason, TransferBlockReason.currentAccountUnknown);
    expect(_plan(_a(), null).rows.length, 1);
    for (final r in TransferBlockReason.values) {
      expect(r.label, isNotEmpty);
      expect(r.action, isNotEmpty);
    }
  });

  test('TG-4 서버 순서·화면 연결', () {
    final srv = File('functions/src/wage/payroll_transfer.ts').readAsStringSync();
    final i = srv.indexOf('export const callableMarkTransferredBatch');
    final lock = srv.indexOf('blocked[id] = XFER_SETTLEMENT_LOCKED;', i);
    final acct = srv.indexOf('const blockReason = srvWageAccountBlockReason(data);', i);
    final stale = srv.indexOf('const staleReason = srvWageSnapshotStaleReason(', i);
    expect(lock > i && acct > lock && stale > acct, isTrue, reason: '서버 판정 순서가 바뀌면 classifyRecord 도 같이');
    final sh = File('functions/src/wage/shared.ts').readAsStringSync();
    expect(sh, contains('if (typeof srcAcc !== "number" || typeof srcBb !== "number") {'));
    expect(sh, contains('if (srcAcc !== cur.account || srcBb !== cur.bankbook) {'));
    final act = File('lib/screens/business_admin/payroll/payroll_payment_dashboard_actions.dart').readAsStringSync();
    expect(RegExp(r'currentVersions: _currentAccountVersions\(\)').allMatches(act).length, 2, reason: '엑셀 + 카드 계좌 줄');
    // [B7 · 2026-12-07] 같은 대상 계약이 공용 getter(isPayableNow = isPayableForTransfer ∧ 중간정산 잠금 아님)로 옮겨 갔다.
    expect(act, contains('if (!r.isPayableNow) return false;'));
    expect(File('lib/models/core/attendance_model.dart').readAsStringSync(),
        contains("isPayableForTransfer && !(activeInterimSettlementId?.isNotEmpty ?? false)"));
  });
}
