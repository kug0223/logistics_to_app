import '../models/core/to_model.dart';
import '../models/core/work_detail_data.dart';
import '../models/ui/admin_to_list_ui_models.dart';
import 'format_helper.dart';

/// [U1 · 판정 A-1 · 2026-12-07] 슬롯 범위(상위) 마감 이유 — 머리와 업무 행이 **같이** 받는 조건.
///
///   none        — 상위 마감 없음(업무 행이 각자 답한다)
///   posting     — 공고 수동 마감 · 사업장 정리(BUSINESS_DEACTIVATED)
///   datePast    — KST 근무일 경과
///   manual      — 슬롯 직접 마감(closedBy)
///   closed      — 슬롯 저장 상태 `closed`(연쇄·스케줄러 마감 포함 — 서버 지원·새 확정이 거부하는 상태)
///   full        — 슬롯 저장 상태 `full` · 슬롯 인원 카운터 충족
///   worksClosed — 슬롯에 내장된 업무가 전부 마감 · 업무 없는 옛 슬롯의 지원 마감 경과
enum SlotScopeClose { none, posting, datePast, manual, closed, full, worksClosed }

/// 마감 상태 판단 — 단일 진실 소스
///
/// [U1 · A-1] **업무 행 판정 1개**([isWorkRowClosed])를 머리·행·배지·목록 필터·명단이 함께 쓴다.
///   머리([isToItemClosed]) = 상위 마감([slotScopeCloseOf]) OR 그 날짜의 **알려진 업무 행이 전부 마감**.
///   열린 행이 하나라도 있으면 모집중. 화면에서 `isEffectivelyClosed || …` 조합식을 따로 쓰지 않는다
///   (test/arch/close_state_guard_test.dart).
///
/// 판단 순서:
///   1. 상위 마감(공고 수동 · 사업장 정리 · 날짜 경과 · 슬롯 직접 마감 · 슬롯 CLOSED · 슬롯 FULL/인원 충족 ·
///      슬롯 내장 업무 전부 마감 · 옛 슬롯 지원 마감) → 마감 — 각 행에도 같은 조건이 적용된다
///   2. 업무 행이 전부 마감(업무 수동 마감 · 지원 마감 경과 · 업무 정원 충족) → 마감
///   3. 업무상세 없음 → 열림(빈 목록의 every=true 로 마감시키지 않는다 · 옛 슬롯 지원 마감은 1에서 본다) [12-06 N2]
///   (슬롯 없음 → 알려진 업무 행이 전부 마감이면 마감, 모르면 열림 [12-06 N2])
class CloseStateUtils {

  /// 슬롯 단위 마감 여부 (카드 머리 · 날짜 칩 · 탭 필터 · 자동 마감 소비처 공용)
  ///
  /// [toItem]      — 판단 대상 슬롯
  /// [masterTO]    — 공고(수동 마감 · 사업장 정리 판단)
  /// [now]         — 현재 시각 (테스트 주입 가능)
  /// [localConfirmed] / [localRequired] — 카드에서 집계한 인원 (null이면 toItem 값 사용)
  static bool isToItemClosed(
    TOItem toItem,
    TOModel masterTO,
    DateTime now, {
    int? localConfirmed,
    int? localRequired,
  }) {
    // 0. TO 레벨 수동마감 — 슬롯 유무와 무관하게 첫 줄(R8P9F 건너뛰기 등가성 · posting_preload_scope_contract EQ-1).
    if (masterTO.isManualClosed) return true;

    if (slotScopeCloseOf(toItem, masterTO, now,
            localConfirmed: localConfirmed, localRequired: localRequired) !=
        SlotScopeClose.none) {
      return true;
    }

    // [12-06 N2 · 실기기2] 슬롯 없음 — 알려진 업무 행이 전부 마감이면 마감, 모르면(빈 목록) 열림.
    if (toItem.slot == null) {
      final known = toItem.workDetails;
      return known.isNotEmpty &&
          known.every((d) => isWorkRowClosed(toItem, masterTO, d, now,
              localConfirmed: localConfirmed, localRequired: localRequired));
    }

    final details = _effectiveDetails(toItem);
    // [12-06 N2] 업무상세가 없는 옛 슬롯 — 슬롯 지원 마감은 상위 조건(worksClosed)에서 이미 봤다. 빈 목록은 열림.
    if (details.isEmpty) return false;

    return details.every((d) => isWorkRowClosed(toItem, masterTO, d, now,
        localConfirmed: localConfirmed, localRequired: localRequired));
  }

  /// [U1 · A-1] 업무 행 마감 여부 — 공고 머리 합성 · 업무 행 · 업무 배지가 같은 답을 낸다.
  ///
  ///   상위 마감([slotScopeCloseOf]) → 마감. 슬롯 저장 상태가 `closed` 인 동안은 업무 자체가 열려 있어도 마감이다
  ///   (서버 지원·새 확정 거부 · 근로자 슬롯 선택과 같은 답). 그 밖에는 업무 수동 마감 · 지원 마감 경과 · 업무 정원 충족.
  ///
  /// [workFull] — 행이 이미 읽은 업무 정원 충족 여부(통계 실패면 false). null 이면 [isWorkFullKnown] 으로 읽는다.
  static bool isWorkRowClosed(
    TOItem toItem,
    TOModel masterTO,
    WorkDetailData work,
    DateTime now, {
    bool? workFull,
    int? localConfirmed,
    int? localRequired,
  }) {
    if (slotScopeCloseOf(toItem, masterTO, now,
            localConfirmed: localConfirmed, localRequired: localRequired) !=
        SlotScopeClose.none) {
      return true;
    }
    if (_isDetailClosed(work, now)) return true;
    return workFull ?? isWorkFullKnown(toItem, work);
  }

  /// 업무 정원 충족 — 업무별 집계를 읽을 수 있을 때만 판정한다(모르면 false · UNKNOWN != FULL).
  ///   카드 업무 행의 `statsFailed` 판정(통계 실패 · 집계 미로드 · identity miss)과 같은 조건이다.
  static bool isWorkFullKnown(TOItem toItem, WorkDetailData work) {
    if (toItem.workDetailStatsFailed || !toItem.hasLoadedStats) return false;
    final stats = work.lookupByIdentity(toItem.workDetailStats);
    if (stats == null) return false;
    return (stats['confirmed'] ?? 0) >= work.requiredCount;
  }

  /// [U1] 상위(슬롯 범위) 마감 이유. [SlotScopeClose.none] 이면 업무 행이 각자 답한다.
  static SlotScopeClose slotScopeCloseOf(
    TOItem toItem,
    TOModel masterTO,
    DateTime now, {
    int? localConfirmed,
    int? localRequired,
  }) {
    // 0. TO 레벨 수동마감 — CF 슬롯 갱신 전(최대 30분)에도 즉시 마감 반영
    if (masterTO.isManualClosed) return SlotScopeClose.posting;

    // 0-1. [SA-DEACT.50] 사업장 정리(비활성 트리거)로 닫힌 공고 — 트리거는 공고 status 만 CLOSED 로 바꾸고 슬롯은
    //   열린 채 둔다. 다른 이유의 공고 CLOSED 는 기존 설계대로 슬롯·업무로 판단한다(재공개는 이 이유를 지운다).
    if (masterTO.status == TOStatus.closed &&
        masterTO.closedReasonCode == 'BUSINESS_DEACTIVATED') {
      return SlotScopeClose.posting;
    }

    final slot = toItem.slot;
    if (slot == null) return SlotScopeClose.none;

    // 1. 날짜 경과
    if (FormatHelper.toKstDate(slot.date).isBefore(FormatHelper.toKstDate(now))) {
      return SlotScopeClose.datePast;
    }

    // 2. 관리자 직접 마감 (closedBy 설정)
    if (slot.closedBy != null) return SlotScopeClose.manual;

    // 3. [U1 · A-1] 슬롯 저장 상태 closed — 연쇄·스케줄러 마감도 업무 열림과 무관하게 마감.
    //   실제 재오픈(업무 재개 → 슬롯 동기화가 OPEN 으로 쓴 뒤)을 읽으면 이 조건이 풀린다.
    if (slot.isClosed) return SlotScopeClose.closed;

    // 4. 인원 충족 (로컬 집계 우선, 없으면 toItem 값) · 슬롯 FULL
    final confirmed = localConfirmed ?? toItem.confirmedCount;
    final required = localRequired ?? toItem.totalRequired;
    if (required > 0 && confirmed >= required) return SlotScopeClose.full;
    if (slot.isFull) return SlotScopeClose.full;

    // 5. 슬롯 내장 업무 전부 마감(SlotModel.isEffectivelyClosed 와 같은 기준 · 시각 주입) ·
    //    업무상세 없는 옛 슬롯은 슬롯 지원 마감(applicationDeadline) [12-06 N2]
    final embedded = slot.workDetails;
    if (embedded.isNotEmpty) {
      if (embedded.every((d) => _isDetailClosed(d, now))) return SlotScopeClose.worksClosed;
    } else {
      final dl = slot.applicationDeadline;
      if (dl != null && now.isAfter(dl)) return SlotScopeClose.worksClosed;
    }
    return SlotScopeClose.none;
  }

  /// 업무상세 단위 마감 여부 — now를 주입받아 DateTime.now() 호출 없이 판단
  static bool _isDetailClosed(WorkDetailData d, DateTime now) {
    // 수동 마감
    if (d.isManualClosed || d.closedAt != null) return true;

    // 마감 시간 경과 — applicationDeadline은 슬롯 생성·수정 시 항상 저장됨
    if (d.applicationDeadline != null && now.isAfter(d.applicationDeadline!)) return true;

    return false;
  }

  /// 사용할 업무상세 결정 (로드된 것 우선, 없으면 슬롯 내장)
  static List<WorkDetailData> _effectiveDetails(TOItem toItem) {
    if (toItem.isWorkDetailLoaded && toItem.workDetails.isNotEmpty) {
      return toItem.workDetails;
    }
    final slotDetails = toItem.slot?.workDetails ?? [];
    return slotDetails.isNotEmpty ? slotDetails : toItem.workDetails;
  }
}
