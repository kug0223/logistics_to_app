part of '../firestore_service.dart';

// [H-M7 · 판정302 §3 C05 · 12-05] 업무 마감·재오픈 뒤 공고(TO) cascade 상태 갱신 — firestore_service 본문에서 옮김(1,500줄 상한).
//   동작 변경 0 · 같은 라이브러리라 _firestore · clearCache 등 그대로 쓴다.
extension ToCascadeFirestore on FirestoreService {
  /// TO의 cascade 상태를 슬롯 기반으로 평가
  ///
  /// - 직접 마감된 TO(closedBy 있음)는 건드리지 않음
  /// - 모든 슬롯 실질적으로 닫힘 → cascade 마감 (closedBy 없음)
  /// - 열린 슬롯 있음 + TO가 cascade 마감 상태 → cascade 재오픈
  ///
  /// [H-M7 · 판정302 §3 C05] 반환 = 성공(또는 바꿀 것 없음) true · 실패 false.
  ///   예전: expectedEditRevision 을 빼먹어 두 요청이 **100% invalid-argument** 로 거부됐고 catch 가 debugPrint 로 삼켜
  ///   화면엔 성공 토스트만 떴다(슬롯은 닫혔는데 공고는 ACTIVE · 재오픈했는데 공고는 CLOSED).
  ///   revision 은 판정에 쓴 **같은 서버 스냅샷**의 값 — 그 사이 다른 관리자가 고쳤다면 서버가 거부한다(최신값 재읽기로 우회 0).
  ///   마감·재개 판정·기록은 서버(srvServerEvaluatedAutoClose / srvServerEvaluatedAutoReopen)가 한다.
  Future<bool> _updateTOCascadeStatus(String toId) async {
    try {
      final toRef = _firestore.collection('tos').doc(toId);
      final toSnap = await toRef.get(const GetOptions(source: Source.server));
      if (!toSnap.exists) return true;
      final toData = toSnap.data()!;
      final rev = (toData['editRevision'] as num?)?.toInt() ?? 0;

      // 직접 마감된 TO — cascade 평가 대상 아님
      if (toData['closedBy'] != null) return true;

      final slotsSnap = await _firestore
          .collection('tos').doc(toId).collection('slots')
          .get(const GetOptions(source: Source.server));
      if (slotsSnap.docs.isEmpty) return true;

      // [R6 J27 D2] 오늘 = KST 근무일 키.
      final today = Kst.today();

      final allClosed = slotsSnap.docs.every((d) {
        final data = d.data();
        if (data['isManualClosed'] == true) return true;
        final status = data['status'] as String? ?? '';
        if (status == SlotStatus.closed || status == SlotStatus.full) return true;
        final dateTs = data['date'] as Timestamp?;
        if (dateTs != null) {
          if (Kst.dayOf(dateTs.toDate()).isBefore(today)) return true;
        }
        return false;
      });

      final toStatus = toData['status'] as String? ?? '';

      // 직접 쓰기 → callableUpdateTO CF 이전 (isSuperAdmin 전용 규칙 우회)
      Future<Object?> cfUpdateTO(Map<String, dynamic> data) =>
          ApiTransport.instance.callRaw(ApiFns.callableUpdateTO, data, timeout: const Duration(seconds: 15));
      if (allClosed && toStatus != TOStatus.closed) {
        await cfUpdateTO({
          'toId': toId,
          'updates': {'status': TOStatus.closed},
          'expectedEditRevision': rev,
        });
        clearCache(toId: toId);
      } else if (!allClosed && toStatus == TOStatus.closed) {
        // 게시 만료(EXPIRED)는 업무 재오픈으로 되살리지 않는다(서버도 같은 판정 · 게시 기간 정책).
        await cfUpdateTO({
          'toId': toId,
          'updates': {'status': TOStatus.active},
          'expectedEditRevision': rev,
        });
        clearCache(toId: toId);
      }
      return true;
    } catch (e) {
      debugPrint('❌ [TO] cascade 상태 동기화 실패: $e');
      return false;
    }
  }
}
