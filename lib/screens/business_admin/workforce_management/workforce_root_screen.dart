// lib/screens/business_admin/workforce_management/workforce_root_screen.dart
//
// 근무 Root — 하단 탭 '근무'. 날짜·사람 중심 운영(지원자 / 근무 현황 / 고정 근로자).
//   마감 관리는 Home·Jobs 경로에 있다.
//
// [설계 원칙]
//   - 공고 controller 는 Shell 이 소유하고 이 화면은 소비만 한다(standalone 진입이면 자체 인스턴스).
//   - 공고 목록 lifecycle(FCM · 복귀 갱신 · dataRevision)은 JobsRootScreen 하나가 맡는다.
//   - 흰 헤더: Home/Jobs 와 같은 디자인 · 하단 safe area 는 Scaffold+BottomNav 가 처리
//
// [사업장 scope]
//   BUSINESS_ADMIN (단일): 사업장명 (controller.knownBusinessNames 캐시 사용)
//   BUSINESS_ADMIN (복수): 전체 사업장
//   SubAdmin: 선택(유효) 사업장 이름 (up.effectiveBusinessId → up.subAdminBusinessNames)
//     — 근무 명단은 그 한 곳만 읽는다(OperationalView._ensureBusinesses).
//   미로드 시: '내 사업장' fallback
//
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../business_scope/business_scope.dart';
import '../../../controllers/workforce_controller.dart';
import '../../../models/core/business_model.dart';
import '../../../permissions/admin_permissions.dart';
import '../../../providers/user_provider.dart';
import '../../../theme/app_colors.dart';
import '../../../utils/admin_business_scope_label.dart';
import 'workforce_operational_view.dart';

class WorkforceRootScreen extends StatefulWidget {
  /// Shell이 소유하는 공유 공고 controller.
  ///
  /// 이 화면은 **소비만** 한다 — 로딩 상태와 사업장 이름만 읽는다.
  /// null이면 standalone 진입이라 자체 인스턴스를 만들고 직접 정리한다.
  final WorkforceController? postingController;

  const WorkforceRootScreen({super.key, this.postingController});

  @override
  State<WorkforceRootScreen> createState() => _WorkforceRootScreenState();
}

class _WorkforceRootScreenState extends State<WorkforceRootScreen> {
  /// 공유 controller. Shell 경로에서는 주입된다.
  late final WorkforceController _controller =
      widget.postingController ?? WorkforceController();

  bool get _ownsController => widget.postingController == null;

  // 공고 목록 lifecycle은 JobsRootScreen 하나가 맡는다 — Shell 의 IndexedStack 이 두 Root 를
  //   함께 mount 하므로 여기서도 돌리면 같은 event 가 공고 조회를 두 벌 돌린다.
  //   이 화면은 공유 controller 의 사업장 이름만 읽는다.
  @override
  void dispose() {
    if (_ownsController) _controller.dispose();
    super.dispose();
  }

  /// 운영 화면이 읽은 사업장 이름(머리말용). null = 아직 모름.
  ///   이 화면은 공고 controller 로드를 기다리지 않는다 — 근무 탭을 먼저 열어도 공고 목록을
  ///   부르지 않고, 머리말 이름은 운영 화면의 `_ensureBusinesses` 결과로 받는다.
  List<String>? _viewBusinessNames;

  void _onBusinessesResolved(List<BusinessModel> list) {
    final names = list.map((b) => b.name).toList(growable: false);
    if (_viewBusinessNames != null && listEquals(_viewBusinessNames, names)) return;
    if (!mounted) return;
    setState(() => _viewBusinessNames = names);
  }

  @override
  Widget build(BuildContext context) {
    final s = _scale(context);
    return Scaffold(
      backgroundColor: AppColors.surface,
      body: SafeArea(
        bottom: false,
        child: ChangeNotifierProvider.value(
          value: _controller,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildHeader(s),
              Expanded(
                child: WorkforceOperationalView(
                  onBusinessesResolved: _onBusinessesResolved,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ── 헤더 — white base, scope chip ──────────────────────────────────
  Widget _buildHeader(double s) {
    return Consumer<WorkforceController>(
      builder: (ctx, controller, _) {
        final up = ctx.read<UserProvider>();
        final scopeLabel = _computeScopeLabel(controller, up);
        return Container(
          padding: EdgeInsets.fromLTRB(20 * s, 12 * s, 16 * s, 10 * s),
          decoration: BoxDecoration(
            color: AppColors.surface,
            border: Border(
              bottom: BorderSide(color: AppColors.grey100, width: 1),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              // 제목 = 하단 탭 라벨 — 탭을 눌러 도착한 곳의 이름이 탭 이름과 같아야 한다.
              Text(
                '근무',
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                  color: AppColors.textPrimary,
                  letterSpacing: -0.5,
                ),
              ),
              if (scopeLabel.isNotEmpty) ...[
                SizedBox(height: 3 * s),
                Row(
                  children: [
                    Icon(
                      Icons.business_outlined,
                      size: 12 * s,
                      color: AppColors.grey500,
                    ),
                    SizedBox(width: 4 * s),
                    Flexible(
                      child: Text(
                        scopeLabel,
                        style: TextStyle(
                          fontSize: 12,
                          color: AppColors.grey500,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  /// 사업장 scope label 계산 — 공고 탭과 같은 resolver를 쓴다.
  ///
  /// 소유자의 범위(managedBusinessIds)는 공고 탭과 같으므로 같은 문구로 설명한다.
  /// SubAdmin 은 다르다 — 이 화면의 근무 명단은 배정 전체가 아니라
  /// **선택(유효) 사업장 한 곳**만 읽는다(`_ensureBusinesses` → `effectiveBusinessId`).
  /// 그래서 '담당 사업장 N곳' 대신 그 선택 사업장으로 설명한다. 선택이 없으면 배정으로 말한다.
  /// - controller.knownBusinessNames: items 0건이어도 마지막 로드 이름 유지
  String _computeScopeLabel(WorkforceController controller, UserProvider up) {
    final user = up.currentUser;
    final selected = up.isSubAdmin ? up.effectiveBusinessId : null;
    return resolveAdminBusinessScopeLabel(
      isSuperAdmin: AdminPermissions.of(context, listen: false).role == AdminRole.superAdmin,
      isSubAdmin: up.isSubAdmin,
      // 사장 범위(A1 범위 출처) — 서브관리자·슈퍼관리자 값은 resolver 가 보지 않는다.
      managedBusinessIds: AdminScopeSnapshot.fromUserProvider(up).scopeIds,
      subAdminBusinessIds:
          selected != null ? [selected] : (user?.subAdminBusinessIds ?? const []),
      subAdminBusinessNames: up.subAdminBusinessNames,
      // 이 화면이 직접 읽은 사업장(운영 화면 `_ensureBusinesses`)이 먼저다 — 공고 controller 가
      //   아직 로드되지 않아도 이름이 나온다. 없으면 controller 가 마지막으로 본 이름.
      loadedBusinessNames: (_viewBusinessNames != null && _viewBusinessNames!.isNotEmpty)
          ? _viewBusinessNames!
          : controller.items.isNotEmpty
              ? controller.items.map((g) => g.businessName).toList()
              : controller.knownBusinessNames,
    );
  }

  double _scale(BuildContext context) {
    final w = MediaQuery.sizeOf(context).width;
    if (w < 360) return 0.82;
    if (w < 400) return 0.92;
    if (w < 480) return 1.0;
    return 1.08;
  }
}
