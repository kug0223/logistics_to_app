import 'package:flutter/material.dart';

import '../../theme/app_colors.dart';
import '../../utils/responsive_helper.dart';

/// [12-07 B4] 일괄 처리 실패 목록 본문 — 'N명의 처리에 실패했습니다.' + 행마다 '이름 · 사유' + 안내 한 줄.
///   급여 확정·마감 창의 실패 본문(옛 `_buildFailureContent`)을 그대로 옮겨 일괄 거절·연장·계약 발송과 함께 쓴다
///   (모양·글자·색 그대로 · 새 스타일 0).
class BatchFailureList extends StatelessWidget {
  final int failCount;
  final List<String> failedLines;
  final String message;
  final String unit;

  const BatchFailureList({
    super.key,
    required this.failCount,
    required this.failedLines,
    required this.message,
    this.unit = '명',
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '$failCount$unit의 처리에 실패했습니다.',
          style: ResponsiveHelper.bodyStyle(context),
        ),
        SizedBox(height: ResponsiveHelper.spacing(context, 10)),
        ...failedLines.map((line) => Padding(
              padding: EdgeInsets.symmetric(vertical: ResponsiveHelper.spacing(context, 2)),
              child: Row(
                children: [
                  Icon(Icons.person_outline,
                      size: ResponsiveHelper.iconSize(context, 14), color: AppColors.warning),
                  SizedBox(width: ResponsiveHelper.spacing(context, 6)),
                  Flexible(child: Text(line, style: ResponsiveHelper.bodyStyle(context))),
                ],
              ),
            )),
        SizedBox(height: ResponsiveHelper.spacing(context, 10)),
        Text(
          message,
          style: ResponsiveHelper.smallStyle(context, color: AppColors.grey500),
        ),
      ],
    );
  }
}
