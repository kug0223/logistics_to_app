// [12-07 B4 · 개념 지도 C4] 확정자 계약서 일괄 발송 — 한 벌.
//
//   예전: 당일 명단(day_applicants_dialog_actions)과 업무별 지원자(work_applicants_dialog_batch '확정자 일괄작성')가
//   같은 루프(5건씩 Future.wait · 'sent'/'already'/'failed')를 따로 가졌고, 실패 사유를 버렸으며
//   결과 문구 단위가 갈렸다('명' ↔ '건'). 이제 여기 한 곳에서 건별 결과를 [BatchOutcome] 으로 모은다.
//
//   세 결과를 구별한다(BULK-DISPATCH):
//     발송됨          — findOrCreate → 사업주 서명 저장까지 끝난 건(서명 저장 뒤에만 성공으로 센다)
//     이미 발송됨      — 서버가 중복 발송을 막은 것(already-exists). 실패가 아니다. 지금 계약 상태는 모르므로 다시 읽는다.
//     실패(이름 · 사유) — 서버 사유는 공용 처리(actionErrorMessage)로만 보인다. 결과 모름이면 다시 읽기 신호.
//
//   단위는 **건**이다 — 한 근무일 = 한 지원서 = 한 독립 계약(같은 사람의 3일 = 3건).
//   동시성 [C01]: 5건씩 병렬 그대로. 날짜를 묶는 번들링은 하지 않는다(건별 findOrCreate → 서명).
library;

import 'dart:math' show min;

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';

import '../api/api_code.dart';
import '../models/core/application_model.dart';
import '../models/core/business_model.dart';
import '../models/core/contract_template_model.dart';
import '../models/core/user_model.dart';
import '../models/core/work_detail_data.dart';
import '../utils/batch_outcome.dart';
import '../utils/dialog_helper.dart';
import '../utils/server_reject_codes.dart' show contractSendFailedMessage;
import '../utils/toast_helper.dart';
import 'contract_service.dart';
import '../presentation/person_name.dart';

/// 발송 대상 한 건 — 지원서 · 근무자(못 읽었으면 null) · 그 건의 근무 정보(못 찾았으면 null).
class ContractDispatchTarget {
  final ApplicationModel application;
  final UserModel? worker;
  final WorkDetailData? workDetail;
  const ContractDispatchTarget({required this.application, this.worker, this.workDetail});

  String get name => PersonName.worker(worker?.nameWithPersonNo);
}

class ContractDispatch {
  ContractDispatch._();

  /// [C01] 한 번에 5건 병렬.
  static const int batchSize = 5;

  /// 대상마다 계약서를 찾거나 만들고 사업주 서명을 저장한다. 건별 결과는 [BatchOutcome](id = 지원서 id).
  ///   [isActive] 가 false 가 되면(창이 닫힘) 남은 묶음을 보내지 않고 null 을 돌려준다.
  static Future<BatchOutcome?> runBatch({
    required List<ContractDispatchTarget> targets,
    required BusinessModel business,
    required List<ContractArticle> articles,
    String? templateId,
    required bool Function() isActive,
    ContractService? service,
  }) async {
    final svc = service ?? ContractService();
    final outcome = BatchOutcome();

    Future<void> processOne(ContractDispatchTarget t) async {
      final app = t.application;
      final worker = t.worker;
      final workDetail = t.workDetail;
      if (worker == null) {
        outcome.fail(app.id, name: t.name, reason: '근무자 정보를 불러오지 못해 보내지 않았어요');
        return;
      }
      if (workDetail == null) {
        outcome.fail(app.id, name: t.name, reason: '근무 정보를 찾지 못해 보내지 않았어요');
        return;
      }
      try {
        final contract = await svc.findOrCreateContract(
          application: app,
          business: business,
          worker: worker,
          workDetail: workDetail,
          articles: articles,
          templateId: templateId, // [DEFECT1-TEMPLATE]
        );
        await svc.saveEmployerSignature(contract: contract);
        outcome.done(app.id);
      } on FirebaseFunctionsException catch (e) {
        if (e.code == ApiCode.alreadyExists) {
          debugPrint('ℹ️ [${app.id}] 이미 발송된 근무 — 중복 발송 차단됨');
          outcome.already(app.id);
          return;
        }
        debugPrint('❌ [${app.id}] 계약서 발송 실패: $e');
        outcome.failWith(app.id, name: t.name, error: e, fallback: contractSendFailedMessage);
      } catch (e) {
        debugPrint('❌ [${app.id}] 계약서 발송 실패: $e');
        outcome.failWith(app.id, name: t.name, error: e, fallback: contractSendFailedMessage);
      }
    }

    for (var i = 0; i < targets.length; i += batchSize) {
      final batch = targets.sublist(i, min(i + batchSize, targets.length));
      await Future.wait(batch.map(processOne));
      if (!isActive()) return null;
    }
    return outcome;
  }

  /// 결과 안내 — 한 줄(실패 있으면 경고) + 실패가 있으면 '이름 · 사유' 목록(단위 건). 두 창이 같은 것을 쓴다.
  static Future<void> showResult(BuildContext context, BatchOutcome outcome, int total) async {
    final r = summary(outcome, total);
    r.warn ? ToastHelper.showWarning(r.text) : ToastHelper.showSuccess(r.text);
    if (outcome.hasFailures && context.mounted) {
      await DialogHelper.showBatchFailures(context,
          title: '일부 계약서 발송 실패', failedLines: outcome.failedLines, unit: '건');
    }
  }

  /// 결과 한 줄(단위 '건'). [warn] = 실패가 있어 경고로 보인다.
  static ({bool warn, String text}) summary(BatchOutcome o, int total) {
    final sent = o.doneCount;
    final already = o.alreadyCount;
    final failed = o.failCount;
    if (failed > 0) {
      return (warn: true, text: '$sent/$total건 계약서 발송 완료. 실패한 $failed건은 사유를 확인한 뒤 다시 시도해주세요.');
    }
    if (already > 0) {
      return (
        warn: false,
        text: sent > 0 ? '$sent건 계약서를 발송했습니다 ($already건은 이미 발송된 근무)' : '$already건은 이미 계약서가 발송된 근무예요',
      );
    }
    return (warn: false, text: '$total건 계약서를 발송했습니다');
  }
}
