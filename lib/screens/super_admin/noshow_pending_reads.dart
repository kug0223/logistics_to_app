/// 노쇼 원장 보류 화면(목록·처리)이 서버와 주고받는 경계.
///
/// 보류 문서(`noshow_ledger_pending`)는 규칙상 클라이언트가 읽을 수 없다 —
/// 조회·해소 모두 기존 `callableMigrateNoShowLedger`(슈퍼관리자 전용)를 쓴다.
///   조회: `{uids:[uid], dryRun:true, includePending:true}`
///   해소: `{uids:[uid], dryRun:false, includePending:true, resolution, reason,
///          requestId, expectedPending:{id, occurrence}}`
/// 열린 보류 목록은 슈퍼관리자 읽기 규칙으로 `noshow_ledger_pending` 을 직접 읽는다([readOpenNoShowPendingDocs]).
/// 벌점 원장은 서버만 쓴다. 시험은 `reads:` 로 대역을 넣는다.
library;

import 'package:cloud_firestore/cloud_firestore.dart';

import '../../api/alfit_api.dart';

class NoShowPendingReads {
  const NoShowPendingReads({required this.migrate, this.targetLabel});

  /// callableMigrateNoShowLedger 원본 응답(Map). 실패는 FirebaseFunctionsException 그대로.
  final Future<Map<String, dynamic>> Function(Map<String, dynamic> data) migrate;

  /// 대상 근로자를 사람이 알아볼 수 있게 — 이름(@아이디). SA 는 users 문서를 읽을 수 있다(규칙).
  ///   보류·알림에는 uid 만 있어서, 화면이 누구에 대한 결정인지 말하지 못했다. 실패하면 null(화면이 '확인하지 못함').
  final Future<String?> Function(String uid)? targetLabel;

  factory NoShowPendingReads.of() => NoShowPendingReads(
        targetLabel: (uid) async {
          final d = (await FirebaseFirestore.instance.collection('users').doc(uid).get()).data();
          if (d == null) return null;
          final name = (d['name'] as String?)?.trim();
          final username = (d['username'] as String?)?.trim();
          if ((name ?? '').isEmpty && (username ?? '').isEmpty) return null;
          return [if ((name ?? '').isNotEmpty) name, if ((username ?? '').isNotEmpty) '(@$username)'].join(' ');
        },
        migrate: (data) async {
          // 안쪽 map 은 Map<Object?, Object?> 로 온다 — 얕은 변환이 아니라 깊게 복사한다(응답 원본 그대로 받기).
          final top = await ApiTransport.instance
              .callRaw(ApiFns.callableMigrateNoShowLedger, data, timeout: const Duration(seconds: 60));
          return top is Map ? _deepMap(top) : <String, dynamic>{};
        },
      );
}

Map<String, dynamic> _deepMap(Map m) =>
    m.map((k, v) => MapEntry(k.toString(), _deep(v)));

Object? _deep(Object? v) {
  if (v is Map) return _deepMap(v);
  if (v is List) return v.map(_deep).toList();
  return v;
}

/// 열린 보류(status OPEN) 문서 최대 [limit] 건 — 목록 화면의 원본. 규칙이 거절하면 예외 그대로(0건으로 바꾸지 않음).
Future<List<({String id, Map<String, dynamic> data})>> readOpenNoShowPendingDocs(int limit) async {
  final snap = await FirebaseFirestore.instance
      .collection('noshow_ledger_pending')
      .where('status', isEqualTo: 'OPEN')
      .limit(limit)
      .get();
  return [for (final d in snap.docs) (id: d.id, data: d.data())];
}
