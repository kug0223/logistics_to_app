import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../../models/core/application_model.dart';
import '../../models/core/business_model.dart';
import '../../models/core/to_model.dart';
import '../../services/firestore_service.dart';
import '../../services/work_type_guide_resolver.dart';
import '../../api/api_code.dart';

/// 일정 상세가 공고를 읽은 결과 — 없음·비공개(권한 거절)·실패를 가른다.
///   공고를 못 읽어도 근로자 자신의 약속(지원서 · 정확히 연결된 본인 계약 스냅샷)은 그대로 보여 주고,
///   실패만 '불러오지 못했어요 · 다시 시도' 로 말한다(없음·비공개를 실패로, 실패를 없음으로 바꾸지 않는다).
enum ScheduleToAccess { ok, missing, denied, failed }

typedef ScheduleToRead = ({TOModel? to, ScheduleToAccess access});

/// [WORKTYPE-SCHEDULE-GUIDANCE] 근로자 일정 상세가 읽는 세 가지.
///
/// 화면이 FirestoreService 를 직접 만들던 자리를 주입 가능하게 했다 — 저장된 업무명과
/// 현재 업무유형 목록이 어긋날 때 무엇을 그리는지 렌더로 고정하기 위해서다.
/// 기본값은 기존 구현 그대로다.
class ScheduleDetailReads {
  final Future<BusinessModel?> Function(String businessId) businessById;
  final Future<TOModel?> Function(ApplicationModel application) toByApplication;
  /// [WORKTYPE-IDENTITY] 업무 안내 원천 — 비활성 포함 전체.
  final Future<WorkTypeCatalog> Function(String businessId) workTypeCatalog;

  /// 공고 읽기 결과(없음·비공개·실패 구분). 주지 않으면 [toByApplication] 결과로 정한다
  ///   (null = 없음 · 예외 = 실패). 공고 문서 단건 get 1회 — 기존 읽기를 대체할 뿐 추가 조회 0.
  final Future<ScheduleToRead> Function(ApplicationModel application)? toReadByApplication;

  const ScheduleDetailReads({
    required this.businessById,
    required this.toByApplication,
    required this.workTypeCatalog,
    this.toReadByApplication,
  });

  /// 기존 구현 — 제품 기본값.
  factory ScheduleDetailReads.of(FirestoreService svc) => ScheduleDetailReads(
        businessById: svc.getBusinessByIdOrThrow, // [R6 J14] 실패는 던짐 — 일정 상세가 선택 정보로 받는다(err-ok)
        toByApplication: svc.getTOByApplication,
        workTypeCatalog: svc.getBusinessWorkTypeCatalog,
        toReadByApplication: readScheduleTo,
      );

  /// 공고 문서 단건 — 없음/소프트 삭제 = missing · permission-denied = denied(비공개 등 · 근로자는 공개 공고만 읽는다) ·
  ///   그 밖 예외·파싱 실패 = failed.
  static Future<ScheduleToRead> readScheduleTo(ApplicationModel app) async {
    final id = app.toId;
    if (id == null || id.isEmpty) return (to: null, access: ScheduleToAccess.missing);
    try {
      final doc = await FirebaseFirestore.instance
          .collection('tos')
          .doc(id)
          .get(const GetOptions(source: Source.server));
      if (!doc.exists) return (to: null, access: ScheduleToAccess.missing);
      final m = TOModel.tryFromMap(doc.data()!, doc.id);
      if (m == null) return (to: null, access: ScheduleToAccess.failed);
      if (m.isSoftDeleted) return (to: null, access: ScheduleToAccess.missing);
      return (to: m, access: ScheduleToAccess.ok);
    } on FirebaseException catch (e) {
      debugPrint('⚠️ [일정 상세] 공고 읽기 ${e.code}');
      return (to: null, access: e.code == ApiCode.permissionDenied ? ScheduleToAccess.denied : ScheduleToAccess.failed);
    } catch (e) {
      debugPrint('⚠️ [일정 상세] 공고 읽기 실패: ${e.runtimeType}');
      return (to: null, access: ScheduleToAccess.failed);
    }
  }

  /// [toReadByApplication] 이 없을 때(시험 주입) — 예전 읽기 결과로 정한다.
  Future<ScheduleToRead> readTo(ApplicationModel app) async {
    final f = toReadByApplication;
    if (f != null) return f(app);
    try {
      final to = await toByApplication(app);
      return (to: to, access: to == null ? ScheduleToAccess.missing : ScheduleToAccess.ok);
    } catch (_) {
      return (to: null, access: ScheduleToAccess.failed);
    }
  }
}
