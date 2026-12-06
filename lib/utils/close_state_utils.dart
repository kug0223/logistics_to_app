import '../models/core/to_model.dart';
import '../models/core/work_detail_data.dart';
import '../models/ui/admin_to_list_ui_models.dart';
import 'format_helper.dart';

/// 마감 상태 판단 — 단일 진실 소스
///
/// TOGroupItem.isClosed / admin_to_group_card / admin_to_item_card 모두 이 함수를 사용.
/// 이 파일 하나만 수정하면 모든 레이어에 반영됨.
///
/// 판단 우선순위:
///   1. 날짜 경과 → 마감
///   2. 관리자 직접 마감 (slot.closedBy != null) → 마감
///   3. 인원 충족 → 마감
///   4. 업무상세 전부 마감 → 마감
///   5. 업무상세 없음 → 슬롯 지원 마감(applicationDeadline) 경과면 마감, 아니면 열림 [12-06 N2]
///   (슬롯 없음 → 알려진 업무상세가 전부 마감이면 마감, 모르면 열림 [12-06 N2])
class CloseStateUtils {

  /// 슬롯 단위 마감 여부 (카드 배지, 탭 필터 공용)
  ///
  /// [toItem]      — 판단 대상 슬롯
  /// [masterTO]    — 하위 호환 유지용 (내부에서 미사용 — applicationDeadline이 항상 저장됨)
  /// [now]         — 현재 시각 (테스트 주입 가능)
  /// [localConfirmed] / [localRequired] — 카드에서 집계한 인원 (null이면 toItem 값 사용)
  static bool isToItemClosed(
    TOItem toItem,
    TOModel masterTO,
    DateTime now, {
    int? localConfirmed,
    int? localRequired,
  }) {
    final slot = toItem.slot;
    final today = FormatHelper.toKstDate(now);

    // [12-06 N2 · 실기기2] 슬롯 없음 — 예전엔 무조건 열림이었다. 업무 행(admin_work_detail)은 같은 경우 업무의
    //   수동 마감·지원 마감으로 '마감'을 그려, 행은 모두 '마감'인데 카드 머리는 '모집중'일 수 있었다.
    //   업무상세를 알면 같은 기준(전부 마감이면 마감)으로 답하고, 모르면 지금처럼 열림.
    if (slot == null) {
      if (masterTO.isManualClosed) return true;
      final known = toItem.workDetails;
      return known.isNotEmpty && known.every((d) => _isDetailClosed(d, now));
    }

    // 0. TO 레벨 수동마감 — CF 슬롯 갱신 전(최대 30분)에도 즉시 마감 반영
    if (masterTO.isManualClosed) return true;

    // 0-1. [SA-DEACT.50] 사업장 정리(비활성 트리거)로 닫힌 공고 — 트리거는 공고 status 만 CLOSED 로 바꾸고 슬롯은
    //   열린 채 둔다. 다른 이유의 CLOSED 는 기존 설계대로 슬롯·업무로 판단한다(재공개는 이 이유를 지운다).
    if (masterTO.status == TOStatus.closed && masterTO.closedReasonCode == 'BUSINESS_DEACTIVATED') return true;

    // 1. 날짜 경과
    if (FormatHelper.toKstDate(slot.date).isBefore(today)) return true;

    // 2. 관리자 직접 마감 (closedBy 설정)
    if (slot.closedBy != null) return true;

    // 3. 인원 충족 (로컬 집계 우선, 없으면 toItem 값)
    final confirmed = localConfirmed ?? toItem.confirmedCount;
    final required  = localRequired  ?? toItem.totalRequired;
    if (required > 0 && confirmed >= required) return true;
    if (slot.isFull) return true;

    // 4. 업무상세 기반 판단
    final details = _effectiveDetails(toItem);
    // [12-06 N2] 업무상세가 없는 옛 슬롯 — 슬롯 지원 마감(SlotModel.isEffectivelyClosed 의 폴백과 같은 기준)을 본다.
    if (details.isEmpty) {
      final dl = slot.applicationDeadline;
      return dl != null && now.isAfter(dl);
    }

    return details.every((d) => _isDetailClosed(d, now));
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
