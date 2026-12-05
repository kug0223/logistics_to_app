// lib/widgets/user/cards/job_image_placeholder.dart

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import '../../../theme/app_colors.dart';
import '../../work_type_icon.dart';
import '../../../utils/responsive_helper.dart';

/// 사업장 대표 이미지가 없을 때 표시하는 ALfit 전용 Placeholder
///
/// 실제 사업장 사진이 없거나 로딩 실패 시 회색 빈 박스 대신 사용.
/// 업무 유형 아이콘 + 연한 브랜드 배경으로 empty-state임을 명확히 표현.
///
/// 이미지 fallback 우선순위:
///   1. 사업장/공고 대표 이미지 (CachedNetworkImage)
///   2. 업무 유형 이미지 (현재 미사용)
///   3. JobImagePlaceholder (본 위젯)
///
/// 다른 사업장의 실제 사진을 fallback으로 절대 사용하지 않는다.
class JobImagePlaceholder extends StatelessWidget {
  /// `to.workDetails.firstOrNull?.workTypeIcon` 등에서 전달
  final String? workTypeIcon;

  /// null이면 부모 위젯이 크기를 결정 (Expanded, AspectRatio 등)
  final double? width;
  final double? height;

  /// 근로자 공고 카드(compact) 사진 칸 전용 명시 인자 — 기본값(null)은 기존 모양 그대로(다른 사용처 무변경).
  ///   값이 있으면 같은 칸 전체를 `WorkTypeIcon.buildWithBackground`(바탕 brandSurface · 그림 conceptNavy · opacity 1)로
  ///   그리고, 그림 크기를 이 값으로 둔다(72·s 칸 28 · 56·s 칸 24).
  final double? clearIconSize;

  const JobImagePlaceholder({
    super.key,
    this.workTypeIcon,
    this.width,
    this.height,
    this.clearIconSize,
  });

  /// AppColors → buildWithBackground 의 색 문자열(6자리) — 팔레트 hex 를 복사하지 않는다.
  static String _hex6(Color c) =>
      (c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase();

  @override
  Widget build(BuildContext context) {
    final glyph = clearIconSize;
    if (glyph != null) {
      // 전달받은 업무유형 아이콘(이모지는 기존 글리프 그대로) · 없으면 공용 `work` 아이콘. 칸 가운데 · 흐림 0.
      final icon = workTypeIcon;
      // 칸(정사각) 전체가 같은 brandSurface — buildWithBackground 의 바탕이 칸을 채워 별도 타일처럼 보이지 않는다.
      final side = width ?? height ?? glyph * 2;
      return Container(
        width: width,
        height: height,
        color: AppColors.brandSurface,
        alignment: Alignment.center,
        child: WorkTypeIcon.buildWithBackground(
          iconString: (icon != null && icon.isNotEmpty) ? icon : 'work',
          iconColor: _hex6(AppColors.conceptNavy),
          backgroundColor: _hex6(AppColors.brandSurface),
          size: glyph,
          containerSize: side,
        ),
      );
    }
    return Container(
      width: width,
      height: height,
      // 연한 ALfit 브랜드 블루 배경 — 실제 사진이 아님을 명확히 구분
      color: AppColors.imagePlaceholderBg,
      child: Center(
        child: _buildIcon(),
      ),
    );
  }

  Widget _buildIcon() {
    final icon = workTypeIcon;
    if (icon != null && icon.isNotEmpty) {
      return Opacity(
        opacity: 0.4,
        child: WorkTypeIcon.buildFromString(
          icon,
          color: AppColors.infoDark,
          size: 28,
        ),
      );
    }
    return Icon(
      Icons.work_outline,
      color: AppColors.infoDark.withValues(alpha: 0.3),
      size: 26,
    );
  }
}

/// [D316 §4.2] compact 카드 사진 칸 배치 세 갈래.
enum JobCardImageMode {
  /// 72·s 왼쪽(제목 묶음 오른쪽)
  left72,

  /// 56·s 왼쪽
  left56,

  /// 72·s 상단 왼쪽 · 옆에 상태행/찜 · 제목부터 아래 전폭
  top72,
}

/// 한 번 정한 배치 — 칸 크기 · 갈래.
class JobCardImagePlan {
  const JobCardImagePlan(this.mode, this.size);
  final JobCardImageMode mode;
  final double size;
  bool get isTop => mode == JobCardImageMode.top72;
}

/// compact 카드의 사진 칸 배치 규칙(카드 · 스켈레톤 공용).
///
/// `W` = 사진 칸과 제목 묶음이 나눠 쓸 실제 폭, `t = TextScaler.scale(16)/16`, gap = `10·s`. 한 번에 정한다:
///   1. `W − 72·s − gap ≥ 160·t` → 72·s 왼쪽
///   2. 아니면 `W − 56·s − gap ≥ 160·t` → 56·s 왼쪽
///   3. 둘 다 부족 → 72·s 를 **상단 왼쪽**에 두고 제목부터 아래 전폭(이전의 숨김 `return 0` 대체 · 글자 보호 유지).
class JobCardImageLayout {
  JobCardImageLayout._();

  static const double _kTextMinBase = 160.0;

  /// 사진 칸과 글자 사이 간격.
  static double gap(BuildContext context) => ResponsiveHelper.spacing(context, 10);

  /// [maxWidth] = 사진 칸과 제목 묶음이 나눠 쓸 폭.
  static JobCardImagePlan plan(BuildContext context, double maxWidth) {
    final s = ResponsiveHelper.spacing(context, 1);
    final t = MediaQuery.textScalerOf(context).scale(16) / 16;
    final g = gap(context);
    if (maxWidth - 72 * s - g >= _kTextMinBase * t) return JobCardImagePlan(JobCardImageMode.left72, 72 * s);
    if (maxWidth - 56 * s - g >= _kTextMinBase * t) return JobCardImagePlan(JobCardImageMode.left56, 56 * s);
    return JobCardImagePlan(JobCardImageMode.top72, 72 * s);
  }
}

/// [IMG1 · 판정302 §6] compact 카드 왼쪽 정사각 사업장 대표사진.
///
/// - [imageUrl] 은 공고의 **서버 썸네일 스냅샷**(256px)만 받는다 — 원본·업무사진·외부 사진 대체 0.
/// - 없음 · 불러오는 중 · 실패 = [JobImagePlaceholder](업무유형 아이콘). 고정 정사각이라 사진 도착 전후 배치 같음.
/// - 보이는 카드만 그린다(ListView.builder) — 목록 전체 미리 받기 0 · 디스크/메모리 캐시는 URL 기준
///   (사진 교체 = 새 파일 경로 = 새 URL 이라 옛 캐시가 남지 않는다).
/// - 장식 요소 — 화면 읽기에서는 건너뛴다(사업장명은 위치 줄이 말한다).
class CompactJobImage extends StatelessWidget {
  const CompactJobImage({
    super.key,
    required this.imageUrl,
    required this.workTypeIcon,
    required this.size,
  });

  final String? imageUrl;
  final String? workTypeIcon;
  final double size;

  @override
  Widget build(BuildContext context) {
    final url = imageUrl;
    // 없음 · 불러오는 중 · 실패 = 선명한 업무유형 아이콘(brandSurface · conceptNavy · 72·s 칸 28 / 56·s 칸 24).
    final s = ResponsiveHelper.spacing(context, 1);
    final placeholder = JobImagePlaceholder(
      workTypeIcon: workTypeIcon,
      width: size,
      height: size,
      clearIconSize: size < 72 * s - 0.5 ? 24 : 28,
    );
    final decodePx = (size * MediaQuery.devicePixelRatioOf(context)).round();
    return ExcludeSemantics(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: SizedBox.square(
          dimension: size,
          child: (url == null || url.isEmpty)
              ? placeholder
              : CachedNetworkImage(
                  imageUrl: url,
                  fit: BoxFit.cover,
                  width: size,
                  height: size,
                  memCacheWidth: decodePx,
                  memCacheHeight: decodePx,
                  fadeInDuration: const Duration(milliseconds: 120),
                  placeholder: (_, __) => placeholder,
                  errorWidget: (_, __, ___) => placeholder,
                ),
        ),
      ),
    );
  }
}
