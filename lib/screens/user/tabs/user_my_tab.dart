// lib/screens/user/tabs/user_my_tab.dart

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../models/core/user_model.dart';
import '../../../providers/user_provider.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/light_app_bar_style.dart';
import '../../../widgets/common/common_widgets.dart';
import '../../common/document_management_screen.dart';
import '../../common/profile_edit_screen.dart';
import '../signature_screen.dart';
import '../my_reviews_screen.dart';
import '../user_contracts_screen.dart';
import '../user_settings_screen.dart';

/// MY 탭 — 사용자 본인 정보·근무 활동 허브
///
/// ## 구조
/// 1. 프로필 헤더 (이름, 가입일)
/// 2. 근무 기록 (완료 근무·총 시간·출근율)
/// 3. 근무 관리 (계약서, 내 서류 관리, 내 서명 → SignatureScreen)
/// 4. 내 정보 (프로필 관리)
/// 5. 설정 (→ UserSettingsScreen)
///
/// ## 신뢰점수 제거 결정
/// 신뢰점수 UI는 사용자에게 노출하지 않는다.
/// 실제 근무 데이터(완료 회수·출근율)로 대체.
/// [BADGE1 · 2026-12-08] 배지는 서버가 한 번도 주지 않아(users.badges writer 0) '나의 활동' 구역과 전체보기 화면을 걷어 냈다.
class UserMyTab extends StatelessWidget {
  const UserMyTab({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: const Text(
          'MY',
          style: TextStyle(fontWeight: FontWeight.w800, letterSpacing: -0.3),
        ),
        backgroundColor: AppColors.surface,
        // [E2-APPBAR-ON-LIGHT] 제목 style 에 색이 없어 테마 흰색을 물려받았다
        //   (에뮬레이터에서 `MY` 가 보이지 않았다). 이 화면만 덮는다.
        titleTextStyle: LightAppBarStyle.title(context),
        iconTheme: LightAppBarStyle.iconTheme,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Container(height: 1, color: AppColors.borderLight),
        ),
      ),
      body: Selector<UserProvider, UserModel?>(
        selector: (_, p) => p.currentUser,
        builder: (context, user, _) {
          if (user == null) {
            return const Center(child: CircularProgressIndicator());
          }
          return ListView(
            children: [
              _ProfileHeader(user: user),
              _CareerSummary(user: user),
              const SizedBox(height: 8),
              _MenuSection(
                title: '근무 관리',
                items: [
                  _MenuItem(
                    icon: Icons.folder_copy_outlined,
                    label: '계약서',
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => const UserContractsScreen()),
                    ),
                  ),
                  _MenuItem(
                    icon: Icons.description_outlined,
                    label: '내 서류 관리',
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => const DocumentManagementScreen()),
                    ),
                  ),
                  _MenuItem(
                    icon: Icons.draw_outlined,
                    label: '내 서명',
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => const SignatureScreen()),
                    ),
                  ),
                  // [.63] 받은 평가 화면은 있었지만 일반 근로자에게 입구가 없었다
                  //   (공용 설정 화면은 근로자가 들어가지 못하고, reviewReceived 알림 writer 도 없다).
                  //   화면은 로그인 사용자 uid 로만 읽고, 공개 전 리뷰는 카드가 가린다.
                  _MenuItem(
                    icon: Icons.star_outline_rounded,
                    label: '받은 평가',
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => const MyReviewsScreen()),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              _MenuSection(
                title: '내 정보',
                items: [
                  _MenuItem(
                    icon: Icons.person_outline,
                    label: '프로필 관리',
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => const ProfileEditScreen()),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              // ── 설정 섹션 ─────────────────────────────────────────
              _MenuSection(
                title: '설정',
                items: [
                  _MenuItem(
                    icon: Icons.settings_outlined,
                    label: '설정',
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => const UserSettingsScreen()),
                    ),
                  ),
                ],
              ),
              // ── 관리자 전환 (하위관리자 전용) ──────────────────────
              if (user.isSubAdmin) ...[
                const SizedBox(height: 8),
                _MenuSection(
                  title: '관리자',
                  items: [
                    _MenuItem(
                      icon: Icons.admin_panel_settings_outlined,
                      label: '관리자 모드로 전환',
                      onTap: () async {
                        final up = context.read<UserProvider>();
                        final bizIds = user.subAdminBusinessIds;
                        if (bizIds.isEmpty) return;
                        String? selected;
                        if (bizIds.length == 1) {
                          selected = bizIds.first;
                        } else {
                          selected = await showDialog<String>(
                            context: context,
                            builder: (ctx) => SimpleDialog(
                              title: const Text('관리자 사업장 선택'),
                              children: [
                                for (final id in bizIds)
                                  SimpleDialogOption(
                                    onPressed: () => Navigator.pop(ctx, id),
                                    child: Text(up.subAdminBusinessNames[id] ?? id),
                                  ),
                              ],
                            ),
                          );
                        }
                        if (selected == null || !context.mounted) return;
                        // switchToAdminMode → notifyListeners() → AuthWrapper 반응형 라우팅 → BusinessAdminShell
                        await up.switchToAdminMode(selected);
                      },
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 48),
            ],
          );
        },
      ),
    );
  }
}

// ── 프로필 헤더 ───────────────────────────────────────────────────

class _ProfileHeader extends StatelessWidget {
  final UserModel user;
  const _ProfileHeader({required this.user});

  static const _initialStyle = TextStyle(
    color: AppColors.textOnDark,
    fontSize: 22,
    fontWeight: FontWeight.w900,
    letterSpacing: -0.5,
  );

  @override
  Widget build(BuildContext context) {
    final initial = user.name.isNotEmpty ? user.name[0] : '?';
    // [DU222 K2] 이니셜(22·OS 글자 배율 그대로)이 원 안에 온전히 들어가도록 원을 키운다.
    //   실제로 확대된 문단의 높이·폭 중 큰 쪽에 여백 16 을 더해 지름으로 쓰고 최소 56 을 지킨다(1.0 배율은 56 그대로).
    //   아바타만 배율을 묶거나 글자를 줄이지 않는다.
    final avatarText = TextPainter(
      text: TextSpan(text: initial, style: DefaultTextStyle.of(context).style.merge(_initialStyle)),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final avatarNeed = (avatarText.height > avatarText.width ? avatarText.height : avatarText.width) + 16;
    avatarText.dispose();
    final avatarSize = avatarNeed > 56 ? avatarNeed.ceilToDouble() : 56.0;
    return Container(
      color: AppColors.surface,
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
      child: Row(
        children: [
          // 이니셜 아바타
          Container(
            width: avatarSize,
            height: avatarSize,
            decoration: const BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(
                colors: [AppColors.infoDark, AppColors.info],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
            ),
            child: Center(
              child: Text(
                initial,
                style: _initialStyle,
              ),
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  user.name,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    color: AppColors.textPrimary,
                    letterSpacing: -0.5,
                  ),
                ),
                const SizedBox(height: 4),
                if (user.createdAt != null)
                  Text(
                    '${user.createdAt!.year}.${user.createdAt!.month.toString().padLeft(2, '0')} 가입',
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.textSecondary,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ── 근무 기록 요약 ────────────────────────────────────────────────

class _CareerSummary extends StatelessWidget {
  final UserModel user;
  const _CareerSummary({required this.user});

  @override
  Widget build(BuildContext context) {
    final attendanceRate = _calcRate(user);
    // [DU219 R1] 기존 분모(완료 근무 + 노쇼)가 0이면 잴 근거가 없다 — 100%를 말하지 않고 '—'·중립색으로 둔다.
    final noRateBase = user.totalWorkDays + user.noShowCount == 0;

    // [DU222 K1] 같은 수준 섹션 제목은 내용 표면 밖, 공용 sectionHeader 위계(20/w700/textPrimary)로 둔다.
    //   표면 안 구분선·14/w800 제목을 걷고 통계·선호 업무는 흰 표면 한 겹에 그대로 둔다(안쪽 들여쓰기는 formatter 0 으로 기존 유지).
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _SectionTitle(title: '근무 기록', top: 24),
        Container(
      color: AppColors.surface,
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _StatRow(
            children: [
              // 완료 근무
              _StatCell(
                value: '${user.totalWorkDays}회',
                label: '완료 근무',
              ),
              _statDivider(),
              // 총 시간 — totalWorkDays > 0 일 때만 표시 (0h 오표시 방지)
              if (user.totalWorkDays > 0 && user.totalWorkHours > 0) ...[
                _StatCell(
                  value: '${user.totalWorkHours.round()}h',
                  label: '총 시간',
                ),
                _statDivider(),
              ],
              // 출근율
              _StatCell(
                value: noRateBase ? '—' : '$attendanceRate%',
                label: '출근율',
                valueColor: noRateBase
                    ? AppColors.textSecondary
                    : attendanceRate >= 90
                        ? AppColors.successDark
                        : attendanceRate >= 70
                            ? AppColors.warningDark
                            : AppColors.error,
              ),
            ],
          ),
          // 선호 업무 칩
          if ((user.preferredWorkTypes ?? []).isNotEmpty) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: (user.preferredWorkTypes ?? [])
                  .map((t) => Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 9, vertical: 4),
                        decoration: BoxDecoration(
                          color: AppColors.grey100,
                          borderRadius: BorderRadius.circular(7),
                          border: Border.all(
                              color:
                                  AppColors.borderLight),
                        ),
                        child: Text(t,
                            style: const TextStyle(
                              fontSize: 12,
                              color: AppColors.textPrimary,
                              fontWeight: FontWeight.w600,
                            )),
                      ))
                  .toList(),
            ),
          ],
        ],
      ),
        ),
      ],
    );
  }

  Widget _statDivider() => Container(
        width: 1,
        height: 28,
        margin: const EdgeInsets.symmetric(horizontal: 16),
        color: AppColors.borderLight,
      );

  int _calcRate(UserModel user) {
    final total = user.totalWorkDays + user.noShowCount;
    if (total == 0) return 100;
    return ((user.totalWorkDays / total) * 100).round();
  }
}

class _StatCell extends StatelessWidget {
  final String value;
  final String label;
  final Color? valueColor;

  const _StatCell({
    required this.value,
    required this.label,
    this.valueColor,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          value,
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w800,
            color: valueColor ?? AppColors.textPrimary,
            letterSpacing: -0.5,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          label,
          style: const TextStyle(
            fontSize: 12,
            color: AppColors.textSecondary,
            fontWeight: FontWeight.w500,
          ),
        ),
      ],
    );
  }
}

/// [DU219 R5] 근무 기록 통계 행 — 셀(값·라벨 한 줄 폭의 큰 쪽)과 구분선(1 + 좌우 16)의 합이
///   본문 폭 안이면 기존 Row 를 그대로 쓰고, 넘치면 글자를 줄이지 않고 셀만 줄바꿈(Wrap)한다.
///   줄바꿈 배치에서는 구분선을 뺀다. 값·라벨·색·순서는 바꾸지 않는다.
class _StatRow extends StatelessWidget {
  final List<Widget> children;
  const _StatRow({required this.children});

  static const _valueStyle = TextStyle(fontSize: 18, fontWeight: FontWeight.w800, letterSpacing: -0.5);
  static const _labelStyle = TextStyle(fontSize: 12, fontWeight: FontWeight.w500);

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final cells = children.whereType<_StatCell>().toList();
        final base = DefaultTextStyle.of(context).style;
        final scaler = MediaQuery.textScalerOf(context);
        final direction = Directionality.of(context);
        double widthOf(String s, TextStyle style) {
          final tp = TextPainter(
            text: TextSpan(text: s, style: base.merge(style)),
            textDirection: direction,
            textScaler: scaler,
            maxLines: 1,
          )..layout();
          final w = tp.width;
          tp.dispose();
          return w;
        }

        var total = 0.0;
        for (final c in cells) {
          final v = widthOf(c.value, _valueStyle);
          final l = widthOf(c.label, _labelStyle);
          total += v > l ? v : l;
        }
        total += (children.length - cells.length) * (1 + 32);
        if (total <= constraints.maxWidth) {
          return Row(children: children);
        }
        return Wrap(spacing: 24, runSpacing: 12, children: cells);
      },
    );
  }
}

// ── 메뉴 섹션 ─────────────────────────────────────────────────────

class _MenuSection extends StatelessWidget {
  final String title;
  final List<_MenuItem> items;

  const _MenuSection({required this.title, required this.items});

  @override
  Widget build(BuildContext context) {
    // [DU222 K1] 제목은 표면 밖 공용 위계로 옮기고(R9 의 회색 12 제목을 대신한다), 메뉴 행은 흰 표면 한 겹에 그대로 둔다.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SectionTitle(title: title),
        Container(
          color: AppColors.surface,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 6),
              ...items,
              const SizedBox(height: 6),
            ],
          ),
        ),
      ],
    );
  }
}

// ── 섹션 제목 ─────────────────────────────────────────────────────

/// [DU222 K1] MY 의 같은 수준 섹션 제목(근무 기록·근무 관리·내 정보·설정·관리자).
///   내용 표면 밖에 공용 위계(CommonWidgets.sectionHeader, AppTextStyles.sectionTitle 20/w700/textPrimary)로 둔다.
///   [BADGE1] 오른쪽 행동(trailing) 분기는 '나의 활동' 전체보기만 썼다 — 구역과 함께 걷어 냈다.
class _SectionTitle extends StatelessWidget {
  final String title;
  final double top;
  const _SectionTitle({required this.title, this.top = 16});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(20, top, 20, 12),
      child: CommonWidgets.sectionHeader(context: context, title: title),
    );
  }
}

// ── 메뉴 아이템 ───────────────────────────────────────────────────

class _MenuItem extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  const _MenuItem({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 13),
        child: Row(children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: AppColors.background,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, color: AppColors.textSecondary, size: 18),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Text(
              label,
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: AppColors.textPrimary,
                letterSpacing: -0.2,
              ),
            ),
          ),
          const Icon(Icons.chevron_right, color: AppColors.grey300, size: 18),
        ]),
      ),
    );
  }
}
