// lib/screens/super_admin/business_approval_settings_screen.dart
// GradientScaffold(지원자 공통 레이아웃) → AppPageScaffold
//   (D0 관리자 표준 flat shell). 이 화면은 headerContent 를 쓰지 않고 헤더에
//   TabBar 도 없으며 가로 스크롤 표도 없다 — 그래서 위젯 이름만 바뀐다.
//   본문의 흰 카드는 flat 배경(grey100) 위에서 그대로 카드로 읽힌다.

import 'package:flutter/material.dart';
import '../../permissions/admin_permissions.dart';
import '../../services/business_approval_settings_service.dart';
import '../../theme/app_colors.dart';
import '../../utils/responsive_helper.dart';
import '../../utils/toast_helper.dart';
import '../../widgets/common/app_page_scaffold.dart';
import '../../utils/loading_state_mixin.dart';
import 'package:provider/provider.dart';
import '../../widgets/common/loading_widget.dart';
import '../../providers/user_provider.dart';
import '../../utils/server_reject_codes.dart' show actionErrorMessage;

/// 사업장 승인 정책 설정 화면 (슈퍼관리자 전용)
/// settings/system.businessAutoApprove 값을 ON/OFF로 전환.
/// ON(기본): 사업장 등록 즉시 CF가 자동 승인 → 관리자가 바로 공고 등록 가능.
/// OFF: 슈퍼관리자가 직접 사업장 목록에서 승인해야 활성화됨.
class BusinessApprovalSettingsScreen extends StatefulWidget {
  const BusinessApprovalSettingsScreen({super.key});

  @override
  State<BusinessApprovalSettingsScreen> createState() =>
      _BusinessApprovalSettingsScreenState();
}

class _BusinessApprovalSettingsScreenState
    extends State<BusinessApprovalSettingsScreen> with LoadingStateMixin {
  bool _autoApprove = true;
  bool _isSaving = false;
  bool _loadFailed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (AdminPermissions.fromUserProvider(context.read<UserProvider>()).role != AdminRole.superAdmin) {
        Navigator.pop(context);
        return;
      }
      _loadSettings();
    });
  }

  Future<void> _loadSettings() async {
    setLoading(true);
    try {
      final saved = await loadBusinessAutoApprove();
      if (saved != null) {
        if (mounted) setState(() => _autoApprove = saved);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _loadFailed = true);
        ToastHelper.showError(actionErrorMessage(e, fallback: '설정을 불러오지 못했어요 · 잠시 뒤 다시 시도해 주세요')); // [12-06 감사10 A10-07] 원문 0
      }
    } finally {
      if (mounted) setLoading(false);
    }
  }

  Future<void> _saveSettings() async {
    if (_isSaving) return;
    setState(() => _isSaving = true);
    try {
      await saveBusinessAutoApprove(_autoApprove);
      if (!mounted) return;
      ToastHelper.showSuccess(_autoApprove ? '자동 승인으로 변경되었습니다' : '수동 승인으로 변경되었습니다');
    } catch (e) {
      if (mounted) ToastHelper.showError(actionErrorMessage(e, fallback: '저장하지 못했어요 · 화면을 다시 열어 현재 설정을 확인해 주세요')); // [12-06 감사10 A10-07]
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppPageScaffold(
      title: '사업장 승인 정책',
      body: isLoading
          ? const LoadingWidget(message: '설정을 불러오는 중...')
          : ListView(
              padding: ResponsiveHelper.listPadding(context),
              children: [
                _buildInfoCard(),
                SizedBox(height: ResponsiveHelper.spacing(context, 24)),
                _buildToggleCard(),
                SizedBox(height: ResponsiveHelper.spacing(context, 16)),
                _buildModeDescription(),
                SizedBox(height: ResponsiveHelper.spacing(context, 32)),
                _buildSaveButton(),
              ],
            ),
    );
  }

  Widget _buildInfoCard() {
    return Container(
      padding: ResponsiveHelper.cardPadding(context),
      decoration: BoxDecoration(
        color: AppColors.infoBg,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(
            Icons.domain_verification_outlined,
            size: ResponsiveHelper.iconSize(context, 32),
            color: AppColors.infoDark,
          ),
          SizedBox(width: ResponsiveHelper.spacing(context, 12)),
          Expanded(
            child: Text(
              '관리자가 사업장을 등록할 때\n자동으로 승인할지 여부를 설정합니다.',
              style: ResponsiveHelper.bodyStyle(context).copyWith(
                color: AppColors.infoDark,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildToggleCard() {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: AppColors.shadow05,
            blurRadius: 10,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: SwitchListTile(
        contentPadding: EdgeInsets.symmetric(
          horizontal: ResponsiveHelper.spacing(context, 20),
          vertical: ResponsiveHelper.spacing(context, 8),
        ),
        title: Text(
          '자동 승인',
          style: ResponsiveHelper.bodyStyle(context).copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        subtitle: Text(
          _autoApprove ? '등록 즉시 자동 승인됨' : '슈퍼관리자 수동 승인 필요',
          style: ResponsiveHelper.smallStyle(
            context,
            color: _autoApprove ? AppColors.success : AppColors.warning,
          ),
        ),
        value: _autoApprove,
        activeThumbColor: AppColors.brand,
        activeTrackColor: AppColors.brand.withValues(alpha: 0.4),
        onChanged: (value) => setState(() => _autoApprove = value),
      ),
    );
  }

  Widget _buildModeDescription() {
    final isAuto = _autoApprove;
    return Container(
      padding: ResponsiveHelper.cardPadding(context),
      decoration: BoxDecoration(
        color: isAuto
            ? AppColors.success.withValues(alpha: 0.08)
            : AppColors.warning.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isAuto
              ? AppColors.success.withValues(alpha: 0.3)
              : AppColors.warning.withValues(alpha: 0.3),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                isAuto ? Icons.check_circle_outline : Icons.pending_outlined,
                size: ResponsiveHelper.iconSize(context, 20),
                color: isAuto ? AppColors.success : AppColors.warning,
              ),
              SizedBox(width: ResponsiveHelper.spacing(context, 8)),
              Text(
                isAuto ? '자동 승인 모드' : '수동 승인 모드',
                style: ResponsiveHelper.bodyStyle(context).copyWith(
                  fontWeight: FontWeight.bold,
                  color: isAuto ? AppColors.success : AppColors.warning,
                ),
              ),
            ],
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 12)),
          Text(
            isAuto
                ? '• 사업장 등록 즉시 Cloud Functions가 자동으로 승인합니다.\n'
                  '• 관리자가 등록 후 바로 공고를 올릴 수 있습니다.\n'
                  '• 소규모·신뢰 환경에서 운영 효율이 높습니다.'
                : '• 사업장 등록 후 "승인대기" 상태로 유지됩니다.\n'
                  '• 슈퍼관리자가 전체 사업장 목록에서 직접 승인해야\n'
                  '  공고 등록이 가능합니다.\n'
                  '• 불법·사기 사업장 사전 차단이 필요한 경우 사용합니다.',
            style: ResponsiveHelper.smallStyle(context).copyWith(height: 1.6),
          ),
        ],
      ),
    );
  }

  Widget _buildSaveButton() {
    return SafeArea(
      top: false,
      child: SizedBox(
        width: double.infinity,
        height: 52,
        child: ElevatedButton(
          // 로드 실패 시 저장 차단 — 기본값(자동승인)으로 잘못 저장 방지
          onPressed: (_isSaving || _loadFailed) ? null : _saveSettings,
          style: ElevatedButton.styleFrom(
            backgroundColor: Theme.of(context).primaryColor,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          child: _isSaving
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: AppColors.textOnDark,
                  ),
                )
              : Text(
                  '저장',
                  style: ResponsiveHelper.bodyStyle(context).copyWith(
                    color: AppColors.textOnDark,
                    fontWeight: FontWeight.bold,
                  ),
                ),
        ),
      ),
    );
  }
}
