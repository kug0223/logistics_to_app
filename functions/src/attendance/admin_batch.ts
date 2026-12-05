// attendance/admin_batch.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import {requireAuth, authorizeBusiness} from "../common/guard";
import {onCall} from "../common/callable";
import {srvNormalizeIdList} from "../common/errors";
import {db} from "../common/firebase";
import {kstDayStartMs} from "../common/kst";

// adminConfirmed 배치 설정 — 관리자 내부 워크플로 플래그
export const callableBatchAdminConfirm = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {businessId, attendanceIds, confirmed} = request.data as {
      businessId: string; attendanceIds: string[]; confirmed: boolean;
    };
    if (!businessId || !Array.isArray(attendanceIds) || attendanceIds.length === 0 || typeof confirmed !== "boolean") {
      throw new HttpsError("invalid-argument", "businessId, attendanceIds, confirmed가 필요합니다.");
    }
    if (attendanceIds.length > 200) {
      throw new HttpsError("invalid-argument", "한 번에 최대 200건까지 처리 가능합니다.");
    }
    // [판정293] 입력 고유화 — 같은 id 두 번이면 응답 수치(처리 수 등)가 틀렸다.
    const acIds = srvNormalizeIdList(attendanceIds as unknown[], "attendanceIds");

    // [J01] 대상 사업장 관계로 판정 — 역할 이름(BUSINESS_ADMIN)으로 권한 플래그를 건너뛰지 않는다.
    await authorizeBusiness(callerUid, businessId, {perm: "canManageWorkers"});
    // [PERM-WORKERS-05] 서브어드민 canManageWorkers 세부 권한 검증 — callableBatchSetNoShow와 대칭

    const now = admin.firestore.FieldValue.serverTimestamp();
    const batch = db.batch();
    const skipped: string[] = [];

    // [SEC] businessId 교차검증을 위해 문서 조회 후 배치 구성
    const snaps = await Promise.all(acIds.map((id) => db.collection("attendance").doc(id).get()));
    for (const snap of snaps) {
      if (!snap.exists) continue;
      // [SEC] 다른 사업장 근태에 adminConfirmed 플래그 설정 차단
      if (snap.data()!.businessId !== businessId) { skipped.push(snap.id); continue; }
      // [5A.1] 미래 날짜 attendance adminConfirm 차단 — 미래 근무를 검토 완료 상태로 만들 이유 없음
      const acWorkDateTs = snap.data()!.workDate as admin.firestore.Timestamp | undefined;
      if (acWorkDateTs) {
        const todayKSTStartMs_ac = kstDayStartMs(Date.now());
        if (acWorkDateTs.toMillis() > todayKSTStartMs_ac) { skipped.push(snap.id); continue; }
      }
      batch.update(snap.ref, {adminConfirmed: confirmed, updatedAt: now});
    }
    await batch.commit();
    return {success: true, processed: acIds.length - skipped.length, skipped};
  }
);
