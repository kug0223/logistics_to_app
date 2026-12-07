// [U1 · 판정 A-1 · 2026-12-07] 공고 머리 ↔ 업무 행 일치 성질 시험 + 명단 머리 회귀 1셀.
//
//   머리(CloseStateUtils.isToItemClosed) == 상위 마감(slotScopeCloseOf != none)
//                                         OR (알려진 업무 행이 있고 전부 isWorkRowClosed).
//   빈 업무 목록 · 슬롯 없음은 기존 명시 fallback(열림 · 옛 슬롯 지원 마감) — 빈 목록 every=true 로 닫지 않는다.
//   성질은 조합 전수(슬롯 상태 × 공고 상위 마감 × 날짜 × 업무 상태 × 통계 상태)로 확인한다.
import 'package:flutter_test/flutter_test.dart';
import 'package:ALfit/models/core/slot_model.dart';
import 'package:ALfit/models/core/to_model.dart';
import 'package:ALfit/models/core/work_detail_data.dart';
import 'package:ALfit/models/ui/admin_to_list_ui_models.dart';
import 'package:ALfit/models/ui/invite_capacity_state.dart';
import 'package:ALfit/utils/close_state_utils.dart';
import 'package:ALfit/utils/format_helper.dart';

TOModel _to({bool manual = false, String status = TOStatus.active, String? reason}) => TOModel(
      id: 'to1',
      businessId: 'biz1',
      businessName: '테스트 사업장',
      type: 'flex',
      title: '테스트 공고',
      creatorUID: 'uid1',
      status: status,
      isManualClosed: manual,
      closedReasonCode: reason,
      deadlineType: 'NONE',
      workDetails: const [],
      totalRequired: 0,
      totalConfirmed: 0,
      totalPending: 0,
      isPublished: true,
      publishMode: 'immediate',
      createdAt: DateTime.utc(2025),
      statusUpdatedAt: DateTime.utc(2025),
    );

WorkDetailData _wd(String id, {DateTime? deadline, bool manual = false, DateTime? closedAt, int required = 2}) =>
    WorkDetailData(
      wdId: id,
      workType: 'W$id',
      startTime: '20:00',
      endTime: '22:00',
      wage: 10000,
      requiredCount: required,
      applicationDeadline: deadline,
      isManualClosed: manual,
      closedAt: closedAt,
    );

SlotModel _slot(DateTime date, {String status = SlotStatus.open, String? closedBy, List<WorkDetailData> embedded = const [], DateTime? deadline}) =>
    SlotModel(
      id: 's1',
      toId: 'to1',
      date: date,
      status: status,
      closedBy: closedBy,
      workDetails: embedded,
      applicationDeadline: deadline,
      createdAt: DateTime.utc(2025),
    );

/// 통계: null = 미로드(UNKNOWN) · failed = 조회 실패 · 그 밖은 업무별 확정 수.
TOItem _item(TOModel to, SlotModel? slot, List<WorkDetailData> works,
    {Map<String, int>? confirmedById, bool failed = false}) {
  final item = TOItem(
    to: to,
    slot: slot,
    confirmedCount: 0,
    pendingCount: 0,
    totalRequired: works.fold(0, (a, w) => a + w.requiredCount),
  );
  if (confirmedById != null) {
    item.setWorkDetails(
      works,
      {for (final w in works) w.canonicalId: {'confirmed': confirmedById[w.canonicalId] ?? 0, 'pending': 0}},
      statsFailed: failed,
    );
  } else {
    item.setWorkDetails(works, const {}, statsFailed: failed);
    if (works.isEmpty) item.resetWorkDetailLoad();
  }
  return item;
}

/// 행들의 합성 — 명세 그대로(구현을 부르지 않고 행 판정만 조합한다).
bool _composite(TOItem item, TOModel to, DateTime now) {
  if (CloseStateUtils.slotScopeCloseOf(item, to, now) != SlotScopeClose.none) return true;
  final rows = item.workDetails.isNotEmpty ? item.workDetails : (item.slot?.workDetails ?? const <WorkDetailData>[]);
  return rows.isNotEmpty && rows.every((w) => CloseStateUtils.isWorkRowClosed(item, to, w, now));
}

void main() {
  // 기준 시각: 2026-10-20 18:00 KST(= 09:00Z) — 근무 20:00 KST, 지원 마감 19:00 KST.
  final now = DateTime.utc(2026, 10, 20, 9);
  final today = DateTime.utc(2026, 10, 19, 15); // 10/20 KST 자정
  final yesterday = DateTime.utc(2026, 10, 18, 15);
  final future = now.add(const Duration(hours: 1));
  final past = now.subtract(const Duration(hours: 1));

  group('[U1-PROP] 머리 == 행 합성', () {
    test('P-1 CLOSED/열린 행 혼합 — 열린 행이 하나면 모집중, 행 답은 각자', () {
      final to = _to();
      final a = _wd('a', deadline: past);
      final b = _wd('b', deadline: future);
      final item = _item(to, _slot(today), [a, b], confirmedById: const {});
      expect(CloseStateUtils.isWorkRowClosed(item, to, a, now), isTrue);
      expect(CloseStateUtils.isWorkRowClosed(item, to, b, now), isFalse);
      expect(CloseStateUtils.isToItemClosed(item, to, now), isFalse);
      expect(CloseStateUtils.isToItemClosed(item, to, now), _composite(item, to, now));
    });

    test('P-2 전 행 마감(지원 마감 · 업무 정원 충족) → 머리 마감', () {
      final to = _to();
      final a = _wd('a', deadline: past);
      final b = _wd('b', deadline: future);
      final item = _item(to, _slot(today), [a, b], confirmedById: {'b': 2});
      expect(CloseStateUtils.isWorkRowClosed(item, to, b, now), isTrue, reason: '업무 정원 충족');
      expect(CloseStateUtils.isToItemClosed(item, to, now), isTrue);
    });

    test('P-3 슬롯 CLOSED + 열린 업무 → 행·머리 모두 마감(A-1) · OPEN 재개 뒤 둘 다 열림', () {
      final to = _to();
      final a = _wd('a', deadline: future);
      final closed = _item(to, _slot(today, status: SlotStatus.closed), [a], confirmedById: const {});
      expect(CloseStateUtils.isWorkRowClosed(closed, to, a, now), isTrue);
      expect(CloseStateUtils.isToItemClosed(closed, to, now), isTrue);
      final reopened = _item(to, _slot(today), [a], confirmedById: const {});
      expect(CloseStateUtils.isWorkRowClosed(reopened, to, a, now), isFalse);
      expect(CloseStateUtils.isToItemClosed(reopened, to, now), isFalse);
    });

    test('P-4 상위 강제 마감(공고 수동 · 사업장 정리 · 날짜 경과) → 머리와 모든 행 마감', () {
      final a = _wd('a', deadline: future);
      for (final c in [
        (_to(manual: true), today),
        (_to(status: TOStatus.closed, reason: 'BUSINESS_DEACTIVATED'), today),
        (_to(), yesterday),
      ]) {
        final item = _item(c.$1, _slot(c.$2), [a], confirmedById: const {});
        expect(CloseStateUtils.isToItemClosed(item, c.$1, now), isTrue);
        expect(CloseStateUtils.isWorkRowClosed(item, c.$1, a, now), isTrue);
      }
    });

    test('P-5 빈 업무 목록 · 슬롯 없음 → 기존 fallback(열림), every=true 로 닫지 않는다', () {
      final to = _to();
      final emptySlot = _item(to, _slot(today), const []);
      expect(CloseStateUtils.isToItemClosed(emptySlot, to, now), isFalse);
      final noSlotUnknown = _item(to, null, const []);
      expect(CloseStateUtils.isToItemClosed(noSlotUnknown, to, now), isFalse);
      // 옛 슬롯 지원 마감 fallback 은 그대로
      final legacyPast = _item(to, _slot(today, deadline: past), const []);
      expect(CloseStateUtils.isToItemClosed(legacyPast, to, now), isTrue);
      // 슬롯 없음 + 공고 수동 마감은 상위 조건
      expect(CloseStateUtils.isToItemClosed(_item(_to(manual: true), null, const []), _to(manual: true), now), isTrue);
    });

    test('P-6 정원 UNKNOWN(통계 실패 · 미로드) → 정원으로 닫지 않는다', () {
      final to = _to();
      final a = _wd('a', deadline: future);
      final failed = _item(to, _slot(today), [a], confirmedById: {'a': 2}, failed: true);
      expect(CloseStateUtils.isWorkFullKnown(failed, a), isFalse);
      expect(CloseStateUtils.isToItemClosed(failed, to, now), isFalse);
      final unloaded = _item(to, _slot(today), [a]);
      expect(CloseStateUtils.isToItemClosed(unloaded, to, now), isFalse);
      // 행이 스스로 읽은 정원(workFull)을 넘기면 그 값을 쓴다
      expect(CloseStateUtils.isWorkRowClosed(failed, to, a, now, workFull: false), isFalse);
    });

    test('P-7 조합 전수 — 머리는 항상 행들의 합성과 같다', () {
      final slotStates = [SlotStatus.open, SlotStatus.closed, SlotStatus.full];
      final tos = [_to(), _to(manual: true), _to(status: TOStatus.closed, reason: 'BUSINESS_DEACTIVATED'), _to(status: TOStatus.closed, reason: 'ALL_SLOTS_EXPIRED')];
      final dates = [today, yesterday];
      WorkDetailData variant(String id, int k) => switch (k) {
            0 => _wd(id, deadline: future),
            1 => _wd(id, deadline: past),
            2 => _wd(id, manual: true),
            _ => _wd(id, deadline: future, closedAt: past),
          };
      final statsModes = <String>['known0', 'knownFull', 'failed', 'unloaded'];
      var n = 0;
      for (final st in slotStates) {
        for (final to in tos) {
          for (final d in dates) {
            for (final closedBy in [null, 'admin']) {
              for (var ka = 0; ka < 4; ka++) {
                for (var kb = -1; kb < 4; kb++) {
                  final works = [variant('a', ka), if (kb >= 0) variant('b', kb)];
                  for (final sm in statsModes) {
                    for (final withSlot in [true, false]) {
                      final slot = withSlot ? _slot(d, status: st, closedBy: closedBy) : null;
                      if (!withSlot && (st != SlotStatus.open || closedBy != null || d != today)) continue;
                      final item = switch (sm) {
                        'known0' => _item(to, slot, works, confirmedById: const {}),
                        'knownFull' => _item(to, slot, works, confirmedById: {'a': 2}),
                        'failed' => _item(to, slot, works, confirmedById: {'a': 2}, failed: true),
                        _ => _item(to, slot, works),
                      };
                      expect(CloseStateUtils.isToItemClosed(item, to, now), _composite(item, to, now),
                          reason: 'slot=$st/$withSlot to=${to.isManualClosed}/${to.status} d=$d by=$closedBy a=$ka b=$kb stats=$sm');
                      n++;
                    }
                  }
                }
              }
            }
          }
        }
      }
      expect(n, greaterThan(1000));
    });
  });

  // 명단 머리(work_applicants_dialog_header `_capacityState`) 회귀 1셀 —
  //   자동 접수 마감(스케줄러: 업무 closedAt · 슬롯 closed TIME_EXPIRED)부터 근무 시작 전까지,
  //   부족·초대 CTA 의 입력(capacity)이 U1 이전과 같다. 이전 답은 HEAD(ee3eab5)의 판정식 사본 [_preU1] 으로 낸다.
  group('[U1-REG] 명단 머리 — 자동 접수 마감 ~ 근무 시작 전', () {
    bool preU1(TOItem item, TOModel to, DateTime at) {
      final slot = item.slot!;
      if (to.isManualClosed) return true;
      if (to.status == TOStatus.closed && to.closedReasonCode == 'BUSINESS_DEACTIVATED') return true;
      if (FormatHelper.toKstDate(slot.date).isBefore(FormatHelper.toKstDate(at))) return true;
      if (slot.closedBy != null) return true;
      if (item.totalRequired > 0 && item.confirmedCount >= item.totalRequired) return true;
      if (slot.isFull) return true;
      final ds = item.workDetails;
      return ds.every((d) => d.isManualClosed || d.closedAt != null || (d.applicationDeadline != null && at.isAfter(d.applicationDeadline!)));
    }

    InviteCapacityState capacity(TOItem item, TOModel to, DateTime at, int? confirmed) => inviteCapacityStateOf(
          canonicalConfirmed: confirmed,
          requiredCount: 2,
          isClosed: CloseStateUtils.isToItemClosed(item, to, at),
        );

    test('REG-1 19:30(자동 마감 저장 뒤) · 19:10(저장 전) — capacity·부족이 U1 이전과 같다', () {
      final to = _to();
      final deadline = DateTime.utc(2026, 10, 20, 10); // 19:00 KST
      final at1930 = DateTime.utc(2026, 10, 20, 10, 30);
      final at1910 = DateTime.utc(2026, 10, 20, 10, 10);
      final autoWd = _wd('a', deadline: deadline, closedAt: deadline);
      final autoSlot = _slot(today, status: SlotStatus.closed, embedded: [autoWd]);
      final before = _wd('a', deadline: deadline);
      final openSlot = _slot(today, embedded: [before]);
      for (final c in [
        (_item(to, autoSlot, [autoWd], confirmedById: const {}), at1930),
        (_item(to, openSlot, [before], confirmedById: const {}), at1910),
      ]) {
        final cap = capacity(c.$1, to, c.$2, 0);
        final old = inviteCapacityStateOf(canonicalConfirmed: 0, requiredCount: 2, isClosed: preU1(c.$1, to, c.$2));
        expect(cap, old);
        expect(staffingShortageOf(capacity: cap, requiredCount: 2, seatedConfirmed: 0),
            staffingShortageOf(capacity: old, requiredCount: 2, seatedConfirmed: 0));
        // 정원 UNKNOWN 은 마감 판정과 무관하게 UNKNOWN(부족 null · 초대 CTA 없음)
        expect(capacity(c.$1, to, c.$2, null), InviteCapacityState.unknown);
      }
    });

    test('REG-2 부족(persistedOpenShortage) 은 저장 상태 기준 그대로 — 자동 마감 저장 전 19:10 은 부족 2', () {
      final to = _to();
      final deadline = DateTime.utc(2026, 10, 20, 10);
      final before = _wd('a', deadline: deadline);
      final item = _item(to, _slot(today, embedded: [before]), [before], confirmedById: const {});
      expect(item.persistedOpenShortage(master: to), 2);
      final autoWd = _wd('a', deadline: deadline, closedAt: deadline);
      final closed = _item(to, _slot(today, status: SlotStatus.closed, embedded: [autoWd]), [autoWd], confirmedById: const {});
      expect(closed.persistedOpenShortage(master: to), 0);
    });
  });
}
