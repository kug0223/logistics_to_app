import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/core/business_model.dart';
import '../screens/business_admin/dialogs/attendance_status_dialog.dart';
import '../screens/business_admin/dialogs/day_applicants_dialog.dart';
import '../screens/business_admin/dialogs/fixed_worker_management_dialog.dart';
import '../utils/business_picker_helper.dart';
import '../utils/toast_helper.dart';
import 'admin_business_context.dart';
import 'scope_resolver.dart';

// 사업장 선택형 대화상자(근태 · 업무별 현황/당일 명단 · 고정 근로자)를 여는 유일한 함수 모음.
//
//   기존 대화상자 생성자를 감싸기만 한다 — 대화상자 내용·읽기·권한은 그대로.
//   여는 사업장은 [BusinessScope.resolve](대상 → 지금 보는 사업장 → 단일 → 공통 선택 시트) 로 정한다.
//   다른 곳에서 이 대화상자들을 직접 만들면 구조 시험이 실패한다(test/arch/business_scope_guard_test.dart).

/// 열기 전에 정한 사업장과 대화상자에 넘길 사업장 목록.
@immutable
class ScopedOpen {
  final String businessId;
  final List<String> businessIds;
  final ScopeSource source;
  const ScopedOpen(this.businessId, this.businessIds, this.source);
}

class AdminScopedDialogs {
  AdminScopedDialogs._();

  static AdminBusinessContext? _ctxOf(BuildContext context) {
    try {
      return Provider.of<AdminBusinessContext>(context, listen: false);
    } on ProviderNotFoundException {
      return null;
    }
  }

  /// 여는 사업장 정하기. null = 열지 않는다(범위 없음 · 선택 시트 취소).
  ///   목록 = [businessIds] → [businesses] 의 id → AdminBusinessContext.scopeIds 순.
  ///   대상 사업장이 목록에 없으면 목록을 그 사업장 하나로 좁힌다(대상 우선).
  static Future<ScopedOpen?> resolveBusiness(
    BuildContext context, {
    String? targetBusinessId,
    List<String>? businessIds,
    List<BusinessModel>? businesses,
  }) async {
    final ctx = _ctxOf(context);
    // [R6 J11] 대상이 없으면 저장된 focus 를 쓰기 전에 읽기(ready)가 끝나길 기다리고, 지금 uid·범위로 다시 확인한다.
    final uidBefore = ctx?.uid;
    if (ctx != null && (targetBusinessId == null || targetBusinessId.isEmpty)) await ctx.ready;
    if (!context.mounted) return null;
    if (ctx != null && ctx.uid != uidBefore) return null; // 기다리는 사이 계정이 바뀌었다 — 열지 않는다.
    var ids = businessIds ?? businesses?.map((b) => b.id).toList() ?? ctx?.scopeIds ?? const <String>[];
    final r = BusinessScope.resolve(
      targetBusinessId: targetBusinessId,
      focusId: ctx?.focusId,
      scopeIds: ids,
    );
    switch (r.source) {
      case ScopeSource.target:
        if (!ids.contains(r.businessId)) ids = [r.businessId!];
        return ScopedOpen(r.businessId!, ids, r.source);
      case ScopeSource.focus:
      case ScopeSource.single:
        return ScopedOpen(r.businessId!, ids, r.source);
      case ScopeSource.none:
        ToastHelper.showWarning('등록된 사업장이 없습니다');
        return null;
      case ScopeSource.all: // 이 모음의 대화상자는 한 사업장씩 보인다 — '전체' 없음.
      case ScopeSource.pick:
        final models = businesses?.where((b) => ids.contains(b.id)).toList();
        final BusinessModel? picked;
        if (models != null && models.isNotEmpty) {
          picked = await BusinessPickerHelper.pickFromList(context, models);
        } else {
          picked = await BusinessPickerHelper.pick(context, includeClosed: true);
        }
        if (picked == null) return null;
        return ScopedOpen(picked.id, ids.contains(picked.id) ? ids : [picked.id], ScopeSource.pick);
    }
  }

  /// 근태(당일 근태 처리). 반환 = 대화상자 결과(변경 있음 true).
  static Future<bool?> openAttendance(
    BuildContext context, {
    required DateTime date,
    String? targetBusinessId,
    String? applicationId,
    List<String>? businessIds,
    List<BusinessModel>? businesses,
  }) async {
    final s = await resolveBusiness(context,
        targetBusinessId: targetBusinessId, businessIds: businessIds, businesses: businesses);
    if (s == null || !context.mounted) return null;
    return showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => AttendanceStatusDialog(
        date: date,
        businessIds: s.businessIds,
        initialBusinessId: s.businessId,
        businesses: businesses,
        initialApplicationId: applicationId,
      ),
    );
  }

  /// 업무별 현황 · 당일 명단(지원자 검토 · 확정 명단).
  static Future<bool?> openDayApplicants(
    BuildContext context, {
    required DateTime date,
    String? targetBusinessId,
    List<String>? businessIds,
    List<BusinessModel>? businesses,
    Future<List<BusinessModel>>? businessesFuture,
    String? filterToId,
  }) async {
    final s = await resolveBusiness(context,
        targetBusinessId: targetBusinessId, businessIds: businessIds, businesses: businesses);
    if (s == null || !context.mounted) return null;
    return showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => DayApplicantsDialog(
        date: date,
        businessIds: s.businessIds,
        businesses: businesses ?? const [],
        businessesFuture: businessesFuture,
        filterToId: filterToId,
        initialBusinessId: s.businessId,
      ),
    );
  }

  /// 고정 근로자 관리.
  static Future<void> openFixedWorkers(
    BuildContext context, {
    required VoidCallback onChanged,
    String? targetBusinessId,
    List<String>? businessIds,
    List<BusinessModel>? businesses,
    DateTime? focusDate,
    String? workerUid,
    String? applicationId,
  }) async {
    final s = await resolveBusiness(context,
        targetBusinessId: targetBusinessId, businessIds: businessIds, businesses: businesses);
    if (s == null || !context.mounted) return;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => FixedWorkerManagementDialog(
        businessIds: s.businessIds,
        businesses: businesses,
        initialBusinessId: s.businessId,
        onChanged: onChanged,
        focusDate: focusDate,
        initialWorkerUid: workerUid,
        initialApplicationId: applicationId,
      ),
    );
  }
}
