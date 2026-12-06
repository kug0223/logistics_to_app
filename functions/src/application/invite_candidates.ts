// application/invite_candidates.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import * as crypto from "crypto";
import {REGION_KEY_SEP, srvRegionKeyOf, srvWorkRegionKeyOfBusiness} from "./shared";
import {_shiftOverlapDayOffsets} from "../common/application";
import {APPLICANT_REVIEW_ALLOWED, authorizeBusiness, requireAuth} from "../common/guard";
import {onCall, srvAssertNotDeletingAccount} from "../common/callable";
import {serializeFirestoreData} from "../common/errors";
import {db} from "../common/firebase";
import {srvIsRealCalendarDate, srvKstDayStartMs, kstDayKey, kstDayStartMs, kstWall} from "../common/kst";

/**
 * [R3-B.4] Request-time rolling 90d no-show count.
 * `_compute90dRestriction`과 동일한 >= cutoff semantics 사용.
 *
 * noShowDates 필드 부재(legacy) → recentNoShowCount conservative fallback.
 * malformed Timestamp entry → 해당 항목만 무시 (callable 전체 실패 방지).
 * nowMs 주입 가능 → 90d boundary 단위 테스트 flaky 방지.
 */
function _countRecentNoShows90d(
  uData: FirebaseFirestore.DocumentData,
  nowMs: number = Date.now()
): number {
  const raw = uData.noShowDates;
  if (raw === undefined || raw === null) {
    // legacy: field missing → conservative fallback (정보 소거 방지)
    return (uData.recentNoShowCount as number | undefined) ?? 0;
  }
  if (!Array.isArray(raw)) {
    // malformed field → conservative fallback
    return (uData.recentNoShowCount as number | undefined) ?? 0;
  }
  const cutoffMs = nowMs - 90 * 24 * 60 * 60 * 1000;
  return (raw as unknown[]).reduce<number>((count, entry) => {
    if (entry != null && typeof (entry as admin.firestore.Timestamp).toDate === "function") {
      try {
        return (entry as admin.firestore.Timestamp).toDate().getTime() >= cutoffMs
          ? count + 1 : count;
      } catch {
        return count; // malformed Timestamp entry 무시
      }
    }
    return count;
  }, 0);
}

// ─── V1 Group Ranking Helpers ─────────────────────────────────────────────────
// [R3-B] callableGetAvailableWorkers 전용 — 운영 callable 내부에서 호출, client 미노출.
// RANKING_QUALITY_SCORE = NONE  /  OPAQUE_SCORE = NO
// WORKTYPE_COUNT_ORDERING = NO  /  TOTAL_WORK_DAYS_ORDERING = NO

/** V1 그룹 분류: A > B > C1 > C2
 *  - recentNoShowCount missing → 0 default (Firestore 미기록 = 노쇼 없음)
 *  - noShow 3+: 이론상 R1 restrictedUntil gate 이전에 탈락, 실제 도달 시 rank last
 *  - targetWorkType undefined → Group A 불가 (workType context 없음)
 */
// [R3-B.4] recentNoShowCount(stale write-time cache) → noShowDates request-time rolling 90d
// C_PLUS 제거: rolling count >= 2 → C2 (restriction 해제 후 soft lower priority recovery)
function _classifyCandidateGroup(
  uData: FirebaseFirestore.DocumentData,
  targetWorkType: string | undefined,
  nowMs: number = Date.now()
): "A" | "B" | "C1" | "C2" {
  const rollingCount = _countRecentNoShows90d(uData, nowMs);
  if (rollingCount >= 2) return "C2"; // 3+ 포함 — restriction 해제 후에도 soft lower priority
  if (rollingCount === 1) return "C1";
  // rollingCount === 0: A or B
  if (targetWorkType) {
    const workTypeStats = uData.workTypeStats as Record<string, number> | undefined;
    if ((workTypeStats?.[targetWorkType] ?? 0) > 0) return "A"; // same work 경험 있음
  }
  return "B"; // 신규 포함 — NO_HISTORY != BAD_HISTORY
}

const _GROUP_PRIORITY: Record<"A" | "B" | "C1" | "C2", number> = {
  A: 0,
  B: 1,
  C1: 2,
  C2: 3,
};

/** Deterministic shift rotation key = sha1(toId|slotId|wdId|uid).
 *  동일 input → 동일 output (process restart/scaling 무관).
 *  delimiter '|': variable-length 필드 collision 감소.
 *  ROTATION_HASH = sha1 (Node built-in crypto, new dependency 없음)
 *  ROTATION_CONTEXT_IDENTITY = toId|slotId|wdId (recruiting unit canonical)
 */
function _rotationKey(
  toId: string,
  slotId: string,
  wdId: string | undefined,
  uid: string
): string {
  return crypto.createHash("sha1")
    .update(`${toId}|${slotId}|${wdId ?? ""}|${uid}`)
    .digest("hex");
}

type _WorkingCandidate = {
  uid: string;
  maskedName: string;
  city: string;
  district?: string;
  _uData: FirebaseFirestore.DocumentData; // ranking 전용 — client DTO에 미포함
};

/** poolComplete==true일 때만 호출.
 *  comparator: [1] group priority [2] deterministic rotation key [3] uid tie-break.
 *  CANDIDATE_COUNT_CHANGED_BY_RANKING = NO (sort only, no filter/dedup)
 */
function _rankCandidates(
  candidates: _WorkingCandidate[],
  targetWorkType: string | undefined,
  ctx: {toId: string; slotId: string; wdId: string | undefined}
): _WorkingCandidate[] {
  return candidates.slice().sort((a, b) => {
    const gA = _classifyCandidateGroup(a._uData, targetWorkType);
    const gB = _classifyCandidateGroup(b._uData, targetWorkType);

    // 1. Group priority (A=0 > B=1 > C1=2 > C2=3)
    const groupDiff = _GROUP_PRIORITY[gA] - _GROUP_PRIORITY[gB];
    if (groupDiff !== 0) return groupDiff;

    // 2. Deterministic shift rotation — 같은 shift 안정, 다른 shift variation 가능
    const keyA = _rotationKey(ctx.toId, ctx.slotId, ctx.wdId, a.uid);
    const keyB = _rotationKey(ctx.toId, ctx.slotId, ctx.wdId, b.uid);
    if (keyA < keyB) return -1;
    if (keyA > keyB) return 1;

    // 3. Stable uid tie-break (sha1 collision 극소수 처리)
    return a.uid < b.uid ? -1 : a.uid > b.uid ? 1 : 0;
  });
}

/**
 * [R2.3 CLOSURE §9] 초대 지역 선택 상한.
 *
 *   구속 조건은 Firestore가 아니라 제품이다:
 *     · dates 상한 60 (기존 계약 — 60일 이상 사전예약 방지)
 *     · inviteKeys = regions × dates → 20 × 60 = 1,200 index entries
 *     · Firestore 한도는 문서당 40,000 index entries → 3%
 *     · 문서 크기: 1,200 × 약 26 bytes ≈ 31KB (1MB 한도의 3%)
 *   가장 많은 시/군/구를 가진 시/도가 경기도 31개이므로, 20개면 한 시/도의
 *   대부분을 덮는다. 임의로 고른 숫자가 아니라 위 두 사실에서 나온 값이다.
 */
const MAX_INVITE_REGIONS = 20;

/** 근무 가능일 상한 — WorkerAvailabilityModel.filterValidDates와 같은 계약. */
const MAX_AVAILABILITY_DATES = 60;

/**
 * 지역과 날짜를 한 쿼리로 좁히기 위한 복합 키 `"<regionKey>#<YYYY-MM-DD>"`.
 * @param {string} regionKey canonical region key
 * @param {string} dateKey KST "YYYY-MM-DD"
 * @return {string} 복합 키
 */
function srvInviteKey(regionKey: string, dateKey: string): string {
  return `${regionKey}#${dateKey}`;
}

/**
 * [R2.3] 초대 받을 지역 설정 — 지원자 본인만.
 *
 *   §21: 관리자/SUB_ADMIN이 근로자의 preference를 바꿀 수 없다.
 *        이 callable은 request.auth.uid 문서만 건드린다 — 대상 uid를 받지 않는다.
 *   §8 : UNSET != OFF. 문서에 inviteEnabled가 아예 없으면 UNSET이다.
 *        `ON인데 지역 0개`는 저장하지 않는다(서버 검증).
 *   §10: homeRegion을 자동으로 초대 지역으로 넣지 않는다 — 여기 기본값이 없다.
 *
 *   쓰는 필드는 CF 전용이다(rules에서 클라이언트 write 차단).
 *   `inviteKeys`는 지역×날짜 복합 키로, 후보 조회가 **두 조건을 모두 서버에서**
 *   좁힐 수 있게 한다(§17 — 전국 스캔 금지).
 */
export const callableSetInviteRegions = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const uid = requireAuth(request);
    const {enabled, regions} = (request.data ?? {}) as {
      enabled?: boolean;
      regions?: Array<{province?: string; city?: string}>;
    };
    if (typeof enabled !== "boolean") {
      throw new HttpsError("invalid-argument", "enabled가 필요합니다.");
    }

    // 지역 정규화 + 검증 — 클라이언트가 보낸 key를 믿지 않고 서버가 만든다.
    const cleaned: Array<{province: string; city: string; key: string}> = [];
    const seen = new Set<string>();
    // [R2.3 FINAL §8] 상한 초과는 **조용히 자르지 않는다.**
    //
    //   `.slice(0, MAX)`로 잘라 저장하면 사용자가 고른 지역이 저장 과정에서
    //   말없이 사라진다. 화면에는 21개가 보이는데 실제로는 20개만 매칭되고,
    //   빠진 지역의 초대는 영문 없이 오지 않는다.
    //   클라이언트도 추가 시점에 막지만, 서버가 최종 방어선이다.
    if ((regions ?? []).length > MAX_INVITE_REGIONS) {
      throw new HttpsError(
        "invalid-argument",
        `초대 받을 지역은 최대 ${MAX_INVITE_REGIONS}곳까지 선택할 수 있어요.`
      );
    }
    for (const r of (regions ?? [])) {
      const rawCity = (r?.city ?? "").trim();
      const rawProvince = (r?.province ?? "").trim();
      if (rawCity.length === 0) continue;
      // 저장·검증·매칭이 **같은 함수**를 쓴다. 표기 정규화가 한 곳에만 있으면
      // 저장된 key와 조회 key가 갈라질 수 없다.
      const key = srvRegionKeyOf(rawProvince, rawCity);
      if (!key) {
        throw new HttpsError(
          "invalid-argument", `알 수 없는 지역입니다: ${rawProvince} ${rawCity}`.trim());
      }
      if (seen.has(key)) continue;
      seen.add(key);
      const sep = key.indexOf(REGION_KEY_SEP);
      const province = key.substring(0, sep);
      const city = key.substring(sep + 1);
      cleaned.push({province, city, key});
    }

    // §8 모순 상태 차단 — ON인데 지역 0개는 저장하지 않는다.
    if (enabled && cleaned.length === 0) {
      throw new HttpsError(
        "failed-precondition", "초대 받을 지역을 한 곳 이상 선택해 주세요.");
    }

    // 불변식과 무관한 읽기는 트랜잭션 밖에서 — 재시도 때 다시 읽을 필요가 없다.
    const uSnap = await db.collection("users").doc(uid).get();
    // [R7-P4.4E.11C.0C.0a.3 §27·§31] 탈퇴 freeze 가 선 계정은 여기서 막는다.
    //   callableSetAvailability 와 같은 문서를 쓰므로 같은 gate 가 필요하다.
    srvAssertNotDeletingAccount(uSnap.data());
    const preHome =
      uSnap.data()?.["homeRegion"] as Record<string, unknown> | undefined;
    const preHomeCity =
      ((preHome?.["city"] as string | undefined) ?? "").trim();

    const avRef = db.collection("worker_availability").doc(uid);
    const regionKeys = cleaned.map((c) => c.key);
    let dateCount = 0;

    // [R2.3 FINAL §1/§2] 트랜잭션 — 단일 문서 write의 원자성은
    //   **서로 다른 callable의 read-modify-write 안전성을 보장하지 않는다.**
    //
    //   두 callable이 같은 문서의 서로 다른 canonical input을 바꾸면서
    //   같은 파생값(inviteKeys)을 계산한다:
    //
    //     초기: dates=[9/22], regions=[오산], keys=[오산#9/22]
    //     A(setAvailability)   read → dates=[9/22], regions=[오산]
    //     B(setInviteRegions)  read → dates=[9/22], regions=[오산]
    //     A write: dates=[9/23], keys=[오산#9/23]
    //     B write: regions=[수원], keys=[수원#9/22]   ← 9/22는 이미 없다
    //
    //   마지막 쓰기가 상대의 최신 입력을 모른 채 파생값을 덮는다. 그 drift는
    //   reader 재검증으로 false positive는 막아도 **false negative(후보 누락)는
    //   복원하지 못한다** — 쿼리에서 이미 빠지기 때문이다.
    //
    //   트랜잭션 안에서 읽으면 충돌 시 Firestore가 재시도하며 상대의 최신
    //   counterpart를 다시 읽어 계산한다. 클라이언트 재시도나 후속 sync에
    //   의존하지 않는다.
    await db.runTransaction(async (tx) => {
      const avSnap = await tx.get(avRef);
      const cur = avSnap.data() ?? {};
      // 근무 가능일은 이 callable의 입력이 아니다 — 트랜잭션 안에서 현재 값을
      // 읽어 파생값을 만든다.
      const dates = ((cur["dates"] as string[] | undefined) ?? [])
        .filter((d) => typeof d === "string" && d.length > 0);
      dateCount = dates.length;

      // OFF면 어떤 초대 지역에도 걸리지 않는다. 선택 목록(inviteRegions)은
      // 남겨 둔다 — 다시 켤 때 처음부터 고르게 하지 않기 위해서다(§11).
      const inviteKeys = enabled ?
        regionKeys.flatMap((k) => dates.map((d) => srvInviteKey(k, d))) :
        [];

      const payload: Record<string, unknown> = {
        uid,
        inviteEnabled: enabled,
        inviteRegions: cleaned.map(
          (c) => ({province: c.province, city: c.city})),
        inviteRegionKeys: enabled ? regionKeys : [],
        inviteKeys,
        inviteUpdatedAt: admin.firestore.FieldValue.serverTimestamp(),
      };
      // 문서가 없으면 기존 스키마 필드도 함께 세운다.
      if (!avSnap.exists) {
        if (preHomeCity.length > 0) payload["city"] = preHomeCity;
        payload["dates"] = [];
      }
      tx.set(avRef, payload, {merge: true});
    });

    return {
      enabled,
      regions: cleaned.map((c) => ({province: c.province, city: c.city})),
      regionKeys,
      dateCount,
    };
  }
);

/**
 * [R2.3 CLOSURE §1~§4] 근무 가능일 — **단일 canonical writer**.
 *
 *   이전 구조:
 *     client가 worker_availability.dates를 직접 쓰고
 *     → 그 다음 callableSyncInviteKeys를 호출해 inviteKeys를 다시 만들었다.
 *
 *   그 사이에 실패하면 `dates`는 저장됐는데 `inviteKeys`는 옛 날짜 그대로다.
 *   두 번의 네트워크 호출을 순서대로 부르는 것은 원자성이 아니다 — 앱 종료,
 *   네트워크 끊김, CF 콜드스타트 타임아웃 모두 그 사이에 들어온다.
 *   그러면 canonical availability와 candidate projection이 갈라진다.
 *
 *   이제 한 번의 문서 write가 `dates`와 파생값 `inviteKeys`를 함께 쓴다.
 *   Firestore 단일 문서 write는 원자적이므로 부분 성공 상태가 생기지 않는다.
 *
 *   (그래도 stale projection을 truth로 믿지는 않는다 — 후보 reader와 invite
 *    writer가 canonical `dates`로 다시 검증한다. 인덱스가 뒤처지면 후보가
 *    적게 나올 뿐, 틀린 사람이 초대되지는 않는다.)
 */
export const callableSetAvailability = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const uid = requireAuth(request);
    const {dates: rawDates} = (request.data ?? {}) as {dates?: unknown};
    if (!Array.isArray(rawDates)) {
      throw new HttpsError("invalid-argument", "dates가 필요합니다.");
    }

    // 날짜 검증 — 클라이언트 필터를 믿지 않고 서버가 다시 한다.
    //   today ~ today+90 (KST), 중복 제거, 정렬, 상한 60.
    const nowMs = Date.now();
    const todayKey = kstDayKey(nowMs);
    const maxKey = kstDayKey(nowMs + 90 * 24 * 3600 * 1000);
    const dates = [...new Set(
      rawDates
        // 형식이 맞아도 없는 날짜("2026-02-31")는 버린다 — 문자열 비교만으로는 통과한다.
        .filter((d): d is string => typeof d === "string" && srvIsRealCalendarDate(d))
        .filter((d) => d >= todayKey && d <= maxKey)
    )].sort().slice(-MAX_AVAILABILITY_DATES);

    // 거주지 city는 기존 스키마 유지 — 사용자가 직접 보내지 않는다.
    //   불변식(inviteKeys = regions × dates)과 무관하므로 트랜잭션 밖에서 읽는다.
    const uSnap = await db.collection("users").doc(uid).get();
    // [R7-P4.4E.11C.0C.0a.3 §27·§31] 탈퇴 freeze 가 선 계정은 여기서 막는다.
    //   이 문서를 지운 직후 다른 기기가 다시 만들면 cleanup 이 무의미해진다.
    //   추가 조회 없이 이미 읽은 snapshot 으로 판단한다.
    srvAssertNotDeletingAccount(uSnap.data());
    const home =
      uSnap.data()?.["homeRegion"] as Record<string, unknown> | undefined;
    const homeCity = ((home?.["city"] as string | undefined) ?? "").trim();
    if (homeCity.length === 0) {
      throw new HttpsError(
        "failed-precondition", "거주 지역을 먼저 설정해 주세요.");
    }
    const homeDistrict = (home?.["district"] as string | undefined) ?? null;

    const avRef = db.collection("worker_availability").doc(uid);
    let inviteKeyCount = 0;

    // [R2.3 FINAL §1/§2] 트랜잭션 — callableSetInviteRegions와 같은 문서의
    //   같은 파생값을 만든다. 각자 한 번의 write를 하더라도, 상대의 최신 입력을
    //   못 본 채 계산한 파생값으로 덮으면 불변식이 깨진다.
    //   충돌 시 Firestore가 재시도하며 최신 inviteRegionKeys를 다시 읽는다.
    await db.runTransaction(async (tx) => {
      const snap = await tx.get(avRef);
      const cur = snap.data() ?? {};
      // 초대 지역은 이 callable의 입력이 아니다 — 현재 값을 읽어 파생값을 만든다.
      const enabled = cur["inviteEnabled"] === true;
      const regionKeys =
        ((cur["inviteRegionKeys"] as string[] | undefined) ?? [])
        .filter((k) => typeof k === "string" && k.length > 0);
      const inviteKeys = enabled ?
        regionKeys.flatMap((k) => dates.map((d) => srvInviteKey(k, d))) :
        [];
      inviteKeyCount = inviteKeys.length;

      const payload: Record<string, unknown> = {
        uid,
        dates,
        city: homeCity,
        inviteKeys,
        updatedAt: admin.firestore.FieldValue.serverTimestamp(),
      };
      if (homeDistrict && homeDistrict.length > 0) {
        payload["district"] = homeDistrict;
      }
      tx.set(avRef, payload, {merge: true});
    });

    return {dates, dateCount: dates.length, inviteKeyCount};
  }
);

/**
 * [R2.3 CLOSURE §7] projection 복구 도구.
 *
 *   정상 경로에는 더 이상 쓰이지 않는다 — callableSetAvailability와
 *   callableSetInviteRegions가 각각 한 번의 write로 파생값까지 쓴다.
 *   이 callable은 그 구조가 생기기 전에 만들어진 문서나, 외부에서 dates만
 *   바뀐 문서를 본인이 직접 교정하는 수단이다. 스케줄러를 만들지 않는다.
 */
export const callableSyncInviteKeys = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const uid = requireAuth(request);
    const avRef = db.collection("worker_availability").doc(uid);
    const snap = await avRef.get();
    if (!snap.exists) return {synced: false, reason: "NO_AVAILABILITY"};
    const d = snap.data() ?? {};
    if (d["inviteEnabled"] !== true) {
      // OFF/UNSET이면 복합 키가 남아 있으면 안 된다.
      if (((d["inviteKeys"] as unknown[] | undefined) ?? []).length > 0) {
        await avRef.update({inviteKeys: []});
      }
      return {synced: true, inviteKeyCount: 0};
    }
    const regionKeys = ((d["inviteRegionKeys"] as string[] | undefined) ?? [])
      .filter((k) => typeof k === "string" && k.length > 0);
    const dates = ((d["dates"] as string[] | undefined) ?? [])
      .filter((x) => typeof x === "string" && x.length > 0);
    const inviteKeys =
      regionKeys.flatMap((k) => dates.map((x) => srvInviteKey(k, x)));
    await avRef.update({inviteKeys});
    return {synced: true, inviteKeyCount: inviteKeys.length};
  }
);

// ─── callableGetAvailableWorkers ─────────────────────────────────────────────
// 특정 TO/슬롯에 근무 가능일을 등록한 인력 후보 조회 (Phase 8.1B)
// Input : { toId, slotId, workDetailId?, pageSize?, cursor? }
// Output: { candidates: [{uid, maskedName, city}], hasMore, nextCursor,
//           totalFound }   ← [R2.3] district(거주 동) 제거
// 보안: BUSINESS_ADMIN/SubAdmin 권한 검증, 개인정보 마스킹 후 반환
export const callableGetAvailableWorkers = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const fnStartMs = Date.now(); // [R3-A1] observability timing
    const data = request.data as {
      toId?: string;
      slotId?: string;
      workDetailId?: string;
      pageSize?: number;
      cursor?: string;
    };
    const {toId, slotId, workDetailId, cursor} = data;
    if (!toId || typeof toId !== "string" || toId.trim() === "") {
      throw new HttpsError("invalid-argument", "toId가 필요합니다.");
    }
    if (!slotId || typeof slotId !== "string" || slotId.trim() === "") {
      throw new HttpsError("invalid-argument", "slotId가 필요합니다.");
    }
    // [R3-A2] MAX_PAGE_SIZE: 기존 시스템 최대 page 크기 — full-pool 임시 bridge boundary로 재사용
    // TEMP_FULL_POOL_BOUND_SOURCE = EXISTING_MAX_PAGE_SIZE
    // NEW_ARBITRARY_RESOURCE_LIMIT_ADDED = NO
    const MAX_PAGE_SIZE = 30;
    const pageSize = Math.min(Math.max(1, Math.round((data.pageSize as number) ?? 20)), MAX_PAGE_SIZE);

    // ── 1. TO → businessId 조회 ──────────────────────────────────────────────
    const toSnap = await db.collection("tos").doc(toId).get();
    if (!toSnap.exists) throw new HttpsError("not-found", "공고를 찾을 수 없습니다.");
    const toData = toSnap.data()!;
    const businessId = toData.businessId as string | undefined;
    if (!businessId) throw new HttpsError("failed-precondition", "공고에 사업장 정보가 없습니다.");

    // ── 2. 관리자 권한 검증 ───────────────────────────────────────────────────
    // [SYSTEM-INTEGRATION-R2.2] 충원의 canonical capability는 canManageTo다.
    //
    //   지금까지 이 endpoint는 membership만 봤다. 그래서 canManageTo가 없는
    //   SubAdmin이 초대 후보 명단을 받을 수 있었다 — 정작 초대
    //   (callableInviteWorker)는 canManageTo를 요구하므로, 보낼 수 없는 사람
    //   목록만 열려 있는 상태였다. 이번에 그 응답에 판단용 profile까지 실리므로
    //   관문을 실제 action과 맞춘다.
    await authorizeBusiness(callerUid, businessId, {perm: "canManageTo"});

    // ── 3. 근무 지역 조회 ────────────────────────────────────────────────────
    // [SYSTEM-INTEGRATION-R2.3 §4] 후보 matching의 기준은 **실제 근무 장소**다.
    //   TO/slot/workDetail 어디에도 근무 장소 필드가 없으므로(전수 확인함)
    //   근무 장소의 source of truth는 businesses다. posting-level override가
    //   생기면 srvWorkRegionKeyOfBusiness 한 곳만 바꾸면 된다.
    const bizSnap = await db.collection("businesses").doc(businessId).get();
    if (!bizSnap.exists) throw new HttpsError("not-found", "사업장을 찾을 수 없습니다.");
    const bizData = bizSnap.data()!;
    const businessCity = (bizData.city as string | undefined) ?? "";
    if (!businessCity) {
      throw new HttpsError("failed-precondition", "사업장 도시 정보가 설정되지 않았습니다.");
    }
    // [R2.3 §5/§20] 지역을 특정하지 못하면 UNKNOWN이다 — 후보 0명이 아니다.
    //   동명 시/군/구(중구·동구 등)를 아무 시/도로나 추측해 매칭하지 않는다.
    const workRegionKey = srvWorkRegionKeyOfBusiness(bizData);
    if (!workRegionKey) {
      throw new HttpsError(
        "failed-precondition",
        "[R2.3] WORK_REGION_UNRESOLVED: 사업장 주소에서 근무 지역을 특정하지 못했습니다."
      );
    }

    // ── 4. 슬롯 → date, workDetails ───────────────────────────────────────────
    const slotSnap = await db.collection("tos").doc(toId).collection("slots").doc(slotId).get();
    if (!slotSnap.exists) throw new HttpsError("not-found", "슬롯을 찾을 수 없습니다.");
    const slotData = slotSnap.data()!;
    const slotDateTs = slotData.date as admin.firestore.Timestamp | undefined;
    if (!slotDateTs) throw new HttpsError("failed-precondition", "슬롯에 날짜 정보가 없습니다.");

    // KST dateKey: "YYYY-MM-DD"
    const slotDateJST = slotDateTs.toDate();
    const dateKey = kstDayKey(slotDateJST.getTime());

    // [SYSTEM-INTEGRATION-R2.3 §17] 지역과 날짜를 **한 쿼리로** 좁힌다.
    //
    //   Firestore는 array-contains를 쿼리당 하나만 허용한다. 지역만 서버에서
    //   좁히고 날짜를 메모리에서 거르면 페이지가 엉뚱하게 비고, 날짜만 좁히면
    //   전국 스캔이 된다. 그래서 지역×날짜 복합 키를 미리 만들어 둔다.
    //   (callableSetInviteRegions / callableSyncInviteKeys가 서버에서 생성)
    //
    //   기존 `city == businessCity` 는 **거주지역 hard gate**였다 — 폐기.
    //   이제 pool은 "이 근무지역의 초대를 받겠다고 직접 설정한 사람"이다.
    const inviteKey = srvInviteKey(workRegionKey, dateKey);

    // ── [R3-A1] Pool observability: count preflight ────────────────────────────
    // 동일 availability 조건으로 eligibility 이전 pool 크기를 관측
    // count() 실패 시 candidate 조회에 영향 없음 (observability failure ≠ matching failure)
    let poolCount = -1; // -1 = count 미획득(오류 또는 미실행)
    try {
      const countSnap = await db.collection("worker_availability")
        .where("inviteKeys", "array-contains", inviteKey)
        .count()
        .get();
      poolCount = countSnap.data().count;
    } catch (countErr) {
      console.log(JSON.stringify({event: "candidatePoolCountError", error: String(countErr)}));
    }

    // workDetail 시간 추출 (startTime/endTime 필터용)
    const rawWDs = (slotData.workDetails as unknown[] | undefined) ?? [];
    let targetStartTime: string | undefined;
    let targetEndTime: string | undefined;
    let targetWdId: string | undefined; // [R1.1-PATCH-2] wdId precision용 canonical identity
    let targetWorkType: string | undefined; // [R3-B] Group A 판단용 workType
    if (workDetailId) {
      // [R7-7] composite 는 정확히 맞고, workType 단독은 **유일할 때만** 맞는다.
      //
      //   예전에는 둘을 한 조건으로 묶고 first-match 로 끝냈다. 같은 workType
      //   정의가 둘인 슬롯에 `홀서빙` 만 넘기면 앞에 있는 시간대가 뽑혔다 —
      //   뒤 시간대를 물어본 관리자는 다른 근무의 후보를 본다(실측).
      //
      //   카운터 쪽 계약은 이미 그렇게 되어 있다. `srvResolveAppWdId` 는
      //   같은 workType 정의가 둘 이상이면 ambiguous 로 두고 아무거나 고르지
      //   않는다. 조회 경로만 다르게 둘 이유가 없다.
      const pick = (wdMap: Record<string, unknown>): void => {
        targetStartTime = wdMap.startTime as string | undefined;
        targetEndTime = wdMap.endTime as string | undefined;
        targetWdId = wdMap.wdId as string | undefined; // [R1.1-PATCH-2]
        targetWorkType = wdMap.workType as string | undefined; // [R3-B]
      };
      const composite = rawWDs.find((wd) => {
        const m = wd as Record<string, unknown>;
        return `${m.workType}_${m.startTime}_${m.endTime}` === workDetailId;
      }) as Record<string, unknown> | undefined;
      if (composite) {
        pick(composite);
      } else {
        const sameType = rawWDs.filter(
          (wd) => (wd as Record<string, unknown>).workType === workDetailId);
        if (sameType.length === 1) {
          pick(sameType[0] as Record<string, unknown>);
        } else if (sameType.length > 1) {
          throw new HttpsError(
            "invalid-argument",
            "같은 업무 이름이 여러 개입니다. 목록에서 근무 시간을 골라 다시 시도해주세요."
          );
        }
      }
      // [R7-6] 맞추지 못한 식별자를 **조용히 다른 업무로 바꾸지 않는다.**
      //
      //   예전에는 무조건 첫 번째 workDetail 로 떨어졌다. Emulator 실측:
      //   업무가 둘인 슬롯에 없는 식별자를 넘기면 응답이 **첫 업무의 후보
      //   목록과 같았다**(물어본 업무와는 달랐다). 관리자는 09:00 근무의
      //   후보를 18:00 근무의 후보로 읽는다.
      //
      //   지원 경로는 이미 같은 규칙을 갖고 있다 —
      //   "composite: exact match 필수 — 실패 시 REJECT (silent fallback 금지)".
      //   읽기 경로만 예외를 둘 이유가 없다.
      //
      //   업무 정의가 하나뿐이면 폴백해도 가리킬 곳이 하나라 모호함이 없다.
      if (!targetStartTime) {
        if (rawWDs.length === 1) {
          const onlyWD = rawWDs[0] as Record<string, unknown>;
          targetStartTime = onlyWD.startTime as string | undefined;
          targetEndTime = onlyWD.endTime as string | undefined;
          targetWdId    = onlyWD.wdId as string | undefined;
          targetWorkType = onlyWD.workType as string | undefined;
        } else if (rawWDs.length > 1) {
          throw new HttpsError(
            "invalid-argument",
            "요청한 업무를 찾을 수 없습니다. 목록을 새로고침한 뒤 다시 시도해주세요."
          );
        }
      }
    } else if (rawWDs.length === 1) {
      // [R1-PATCH-3] workDetailId 미전달 + 단일 workDetail → 시간 충돌 검사 수행 가능
      const singleWD = rawWDs[0] as Record<string, unknown>;
      targetStartTime = singleWD.startTime as string | undefined;
      targetEndTime   = singleWD.endTime   as string | undefined;
      targetWdId      = singleWD.wdId as string | undefined; // [R1.1-PATCH-2]
      targetWorkType  = singleWD.workType as string | undefined; // [R3-B]
    }

    // ── 5. worker_availability 쿼리 ──────────────────────────────────────────
    // [R3-A2] Bounded retrieval: FULL_POOL vs LEGACY_PAGED
    //
    // FULL_POOL 조건: cursor==null AND count()성공 AND poolCount <= MAX_PAGE_SIZE
    //   → 전체 pool eligibility 검사 가능 (R3-B global ranking 준비)
    //   → race guard: .limit(MAX_PAGE_SIZE + 1) fetch 후 overflow 확인
    //
    // LEGACY_PAGED 조건: count실패 OR poolCount > MAX_PAGE_SIZE OR cursor!=null
    //   → 기존 cursor-based pagination 그대로 (안전한 degraded path)
    //
    // RANKING_APPLIED = NO (이번 Phase — R3-B에서 적용)
    let avDocs: FirebaseFirestore.QueryDocumentSnapshot<FirebaseFirestore.DocumentData>[];
    let hasMore: boolean;
    let nextCursor: string | null;
    let poolComplete: boolean;
    let retrievalMode: "full_pool" | "legacy_paged";

    const useFullPool = !cursor && poolCount >= 0 && poolCount <= MAX_PAGE_SIZE;

    if (useFullPool) {
      // FULL_POOL: race safety를 위해 MAX_PAGE_SIZE + 1 fetch
      const fullSnap = await db.collection("worker_availability")
        .where("inviteKeys", "array-contains", inviteKey)
        .limit(MAX_PAGE_SIZE + 1)
        .get();

      if (fullSnap.docs.length <= MAX_PAGE_SIZE) {
        // count-fetch race 없음 → 전체 pool 확보
        avDocs = fullSnap.docs;
        hasMore = false;
        nextCursor = null;
        poolComplete = true;
        retrievalMode = "full_pool";
      } else {
        // [R3-A2] Race detected: count 이후 신규 doc 추가됨
        // → LEGACY_PAGED fallback (extra query 없이 fetched docs 재사용)
        const firstPageDocs = fullSnap.docs.slice(0, pageSize);
        avDocs = firstPageDocs;
        hasMore = true;
        nextCursor = firstPageDocs[firstPageDocs.length - 1]?.id ?? null;
        poolComplete = false;
        retrievalMode = "legacy_paged";
      }
    } else {
      // LEGACY_PAGED: 기존 cursor-based pagination 그대로
      let legacyQuery = db.collection("worker_availability")
        .where("inviteKeys", "array-contains", inviteKey)
        .limit(pageSize + 1);
      if (cursor) {
        const cursorDoc = await db.collection("worker_availability").doc(cursor).get();
        if (cursorDoc.exists) legacyQuery = legacyQuery.startAfter(cursorDoc);
      }
      const legacySnap = await legacyQuery.get();
      const legacyHasMore = legacySnap.docs.length > pageSize;
      const legacyDocs = legacyHasMore ? legacySnap.docs.slice(0, pageSize) : legacySnap.docs;
      avDocs = legacyDocs;
      hasMore = legacyHasMore;
      nextCursor = legacyHasMore ? legacyDocs[legacyDocs.length - 1].id : null;
      poolComplete = false;
      retrievalMode = "legacy_paged";
    }

    if (avDocs.length === 0) {
      // [R3-A1/R3-A2] Early-exit 경로도 logging
      console.log(JSON.stringify({
        event: "candidatePoolStats",
        poolCount,
        pageFetchedCount: 0,
        pageEligibleCount: 0,
        pageSize,
        hasMore: false,
        retrievalMode,
        poolComplete,
        elapsedMs: Date.now() - fnStartMs,
      }));
      return {candidates: [], hasMore: false, nextCursor: null, totalFound: 0, poolComplete};
    }

    // ── 6. users batch read ──────────────────────────────────────────────────
    const uidList = avDocs.map((d) => d.id);
    const userRefs = uidList.map((uid) => db.collection("users").doc(uid));
    const userSnaps = await db.getAll(...userRefs);

    // ── 7. 기존 지원서 조회 (중복 후보 제거용) ───────────────────────────────
    // PENDING/INVITED/CONFIRMED/CONTRACT_PENDING: 슬롯 레벨 exclusion
    // [R1.1-PATCH-2] REJECTED/EXPIRED: wdId 레벨 precision
    //   - EXPIRED: 항상 INVITED 흐름 → wdId 동일 시 suppression
    //   - REJECTED + invitedAt 존재: 근로자 스스로 거절(INVITE_DECLINED) → wdId 동일 시 suppression
    //   - REJECTED + invitedAt 없음: 관리자가 PENDING 거절 → 재초대 허용 (suppression 안 함)
    const existingAppsSnap = await db.collection("applications")
      .where("toId", "==", toId)
      .where("slotId", "==", slotId)
      .where("status", "in", ["PENDING", "INVITED", "CONFIRMED", "CONTRACT_PENDING", "REJECTED", "EXPIRED"])
      .get();
    const existingUids = new Set<string>();
    const rejExpUids   = new Set<string>(); // [R1.1-PATCH-2] wdId-precision 거절/만료자
    for (const d of existingAppsSnap.docs) {
      const dData   = d.data();
      const dStatus = dData.status as string;
      const dUid    = dData.uid    as string;
      if (dStatus === "REJECTED" || dStatus === "EXPIRED") {
        // wdId precision: targetWdId와 문서 wdId 모두 있으면 비교, 하나라도 없으면 슬롯 레벨 fallback
        const dWdId = dData.wdId as string | undefined;
        if (targetWdId && dWdId && dWdId !== targetWdId) continue; // 다른 wdId → 다른 recruiting unit
        if (dStatus === "REJECTED") {
          // 관리자 PENDING 거절(invitedAt 없음)은 재초대 허용 — suppression 제외
          const dInvitedAt = dData.invitedAt;
          if (dInvitedAt === undefined || dInvitedAt === null) continue;
        }
        rejExpUids.add(dUid);
      } else {
        existingUids.add(dUid);
      }
    }

    // ── 8. 당일 CONFIRMED 조회 (시간 겹침 체크용, 전체 사업장 — USER-SCOPED) ─────
    // [Phase 8.1B.1] businessId 필터 제거 → 타 사업장 확정 근무도 포함
    // [12-06 R3] 전날 야간·다음 날 새벽도 실제 구간이 겹칠 수 있다 — 근무일 차이(dayOffset = 확정 근무일 − 대상일)를 같이 든다.
    let confirmedOnDate: Array<{startTime?: string; endTime?: string; uid: string; dayOffset: number}> = [];
    if (targetStartTime && targetEndTime) {
      // [R7-6] 하루 경계를 **KST 기준 instant** 로 만든다.
      //
      //   예전에는 `new Date(연, 월, 일)` 이었다. 그 생성자는 런타임 TZ 로
      //   해석되고 Cloud Functions 는 UTC 라, KST 성분을 넣으면 창이 9시간
      //   밀렸다. `workDate` 는 항상 KST 자정 instant 이므로, 그 창은 그 날
      //   확정자를 하나도 못 보고 **다음 날** 확정자를 보게 된다.
      //   Emulator 실측으로 양쪽을 확인했다 — 같은 날 확정자는 후보에 남고,
      //   하루 뒤 확정자가 오늘 후보에서 빠졌다.
      const conflictDayStartMs = srvKstDayStartMs(slotDateJST.getTime());
      const dateStart =
        admin.firestore.Timestamp.fromMillis(conflictDayStartMs - 86400000);
      const dateEnd =
        admin.firestore.Timestamp.fromMillis(conflictDayStartMs + 2 * 86400000);
      // 전체 사업장 대상 — uid 기반으로 필터링하므로 businessId 불필요
      const conflictSnap = await db.collection("applications")
        .where("status", "in", ["CONFIRMED", "CONTRACT_PENDING"])
        .where("workDate", ">=", dateStart)
        .where("workDate", "<", dateEnd)
        .limit(1000)
        .get();
      confirmedOnDate = conflictSnap.docs.map((d) => {
        const wdTs = d.data().workDate as admin.firestore.Timestamp | undefined;
        const dayStart = wdTs ? srvKstDayStartMs(wdTs.toMillis()) : conflictDayStartMs;
        return {
          uid: d.data().uid as string,
          startTime: d.data().startTime as string | undefined,
          endTime:   d.data().endTime   as string | undefined,
          dayOffset: Math.round((dayStart - conflictDayStartMs) / 86400000),
        };
      });
    }

    // ── 9. 필터 + 마스킹 ─────────────────────────────────────────────────────
    // [R3-B] 내부 working list (_uData = ranking 전용, client DTO 미포함)
    const workingCandidates: _WorkingCandidate[] = [];

    for (let i = 0; i < uidList.length; i++) {
      const uid = uidList[i];
      const userSnap = userSnaps[i];

      // 블랙리스트 / 계정 상태
      if (!userSnap.exists) continue;
      const uData = userSnap.data()!;
      if (uData.isBlacklisted === true) continue;
      if ((uData.accountStatus as string | undefined) !== "active") continue;
      // [R1-PATCH-1] restrictedUntil — 플랫폼 제재 중 근로자 후보 제외
      const candidateRestrictedUntil = uData.restrictedUntil as admin.firestore.Timestamp | undefined;
      if (candidateRestrictedUntil && candidateRestrictedUntil.toDate() > new Date()) continue;

      // 이미 지원/초대/확정된 근로자 제외 + [R1.1-PATCH-2] 동일 wdId 근로자-거절/만료자 제외
      if (existingUids.has(uid) || rejExpUids.has(uid)) continue;

      // [SYSTEM-INTEGRATION-R2.3 §1/§13] 거주지역 hard gate 제거.
      //
      //   이전 코드: `if (userCity !== businessCity) continue;`
      //   거주지가 곧 초대 동의라고 본 것이다. 실제 근로자는 본업 근처, 이동
      //   중, 생활권 인접지역에서 일한다. 그리고 city 문자열 비교는 서울 중구와
      //   부산 중구를 같은 지역으로 봤다.
      //
      //   이제 자격은 **지원자가 직접 그 근무지역의 초대를 허용했는가**다.
      //   pool 쿼리(inviteKeys array-contains)가 이미 지역+날짜를 보장하지만,
      //   문서가 stale할 수 있으므로 여기서 canonical 필드로 재확인한다.
      //
      // [R2.3 CLOSURE §3] inviteKeys는 **인덱스**다. truth가 아니다.
      //   pool 쿼리는 그 인덱스로 문서를 찾지만, 자격은 canonical 필드로 다시
      //   판정한다. 인덱스가 뒤처져도 없는 자격이 생기지는 않는다 —
      //   후보가 적게 나올 뿐이고, 그건 다음 저장에서 복구된다.
      const avData = avDocs[i].data();
      if (avData["inviteEnabled"] !== true) continue;
      const avRegionKeys = (avData["inviteRegionKeys"] as string[] | undefined) ?? [];
      if (!avRegionKeys.includes(workRegionKey)) continue;
      const avDates = (avData["dates"] as string[] | undefined) ?? [];
      if (!avDates.includes(dateKey)) continue;
      // [R2.3 §18/§19] 거주지역은 더 이상 관리자에게 보내지 않는다.
      //
      //   관리자가 알아야 할 사실은 하나다 — "이 사람이 이 근무지역의 초대를
      //   허용했다". 그가 어디 사는지, 어느 동인지는 초대 판단에 필요 없고,
      //   후보 행에 `수원시`가 뜨면 거주지로 오해된다. 지원자가 설정한 초대
      //   지역 **목록 전체**도 보내지 않는다(§18).
      const userDistrict: string | undefined = undefined;

      // [Phase 8.1B.1] 시간 겹침 체크 — USER-SCOPED (전체 사업장)
      // [12-06 R3] 근무일이 붙은 실제 구간 비교(_shiftOverlapDayOffsets · 좌석 엔진과 같은 판정)
      if (targetStartTime && targetEndTime) {
        const hasConflict = confirmedOnDate.some((c) => {
          if (c.uid !== uid || !c.startTime || !c.endTime) return false;
          return _shiftOverlapDayOffsets(targetStartTime!, targetEndTime!, c.startTime, c.endTime).includes(c.dayOffset);
        });
        if (hasConflict) continue;
      }

      // 이름 마스킹: "김의관" → "김○○"
      const rawName = (uData.name as string | undefined) ?? "";
      const maskedName = rawName.length > 0
        ? rawName[0] + "○".repeat(Math.max(0, rawName.length - 1))
        : "○○○";

      workingCandidates.push({uid, maskedName, city: businessCity, district: userDistrict, _uData: uData});
    }

    // ── [R3-B] V1 Group Ranking ───────────────────────────────────────────────
    // RANKING_APPLY_CONDITION = poolComplete == true
    // poolComplete==false → page order 그대로 (PARTIAL_POOL_SORT_APPLIED = NO)
    let rankingApplied = false;
    const groupCounts = {a: 0, b: 0, c1: 0, c2: 0}; // [R3-B.4] C_PLUS 제거
    let rankedWorking: _WorkingCandidate[];

    if (poolComplete) {
      rankedWorking = _rankCandidates(
        workingCandidates,
        targetWorkType,
        {toId, slotId, wdId: targetWdId}
      );
      rankingApplied = true;
      // group distribution (PII 없음 — observability용)
      for (const c of rankedWorking) {
        const g = _classifyCandidateGroup(c._uData, targetWorkType);
        if (g === "A") groupCounts.a++;
        else if (g === "B") groupCounts.b++;
        else if (g === "C1") groupCounts.c1++;
        else if (g === "C2") groupCounts.c2++;
      }
    } else {
      rankedWorking = workingCandidates; // page order 유지
    }

    // ── [R7.2A] 이번 주 이 사업장 실제 근무 횟수 집계 ────────────────────────
    // N+1 금지: 1회 batch query (businessId + workDate range) → uid별 메모리 집계
    // COUNT: status in [present, late, early_leave]
    // EXCLUDE: absent, NO_SHOW, attendance 없음, 미래 confirmed
    // WEEKLY_READ_AMPLIFICATION = FULL_POOL:LOW (1회 only) / PAGED:MEDIUM (per CF call)
    // TARGET_BUSINESS_ONLY = YES (TO에서 resolve된 businessId만 사용)
    // [R7.2A.2] UNKNOWN != ZERO: query 성공 여부를 별도 플래그로 전달
    // weeklyContextAvailable=false → 클라이언트는 weeklyBusinessCount 값을 사실로 사용하지 않음
    let weeklyContextAvailable = false;
    const weeklyCountMap = new Map<string, number>();
    if (rankedWorking.length > 0) {
      try {
        const nowForWeekly = new Date(fnStartMs); // request 시점까지만 (미래 confirmed 제외)
        // KST 이번 주 월요일 00:00 (UTC+9 고정, 한국 DST 없음)
        const kstDow = kstWall(fnStartMs).weekday; // 0=일, 1=월, ..., 6=토
        const daysFromMon = kstDow === 0 ? 6 : kstDow - 1;
        const weekStartUtc = new Date(kstDayStartMs(fnStartMs) - daysFromMon * 24 * 60 * 60 * 1000);

        const weeklySnap = await db.collection("attendance")
          .where("businessId", "==", businessId)
          .where("workDate", ">=", admin.firestore.Timestamp.fromDate(weekStartUtc))
          .where("workDate", "<=", admin.firestore.Timestamp.fromDate(nowForWeekly))
          .get();

        const countedStatuses = new Set(["present", "late", "early_leave"]);
        for (const aDoc of weeklySnap.docs) {
          const aData = aDoc.data();
          const aUid    = aData.userId as string | undefined; // AttendanceModel.userId (uid 아님)
          const aStatus = aData.status as string | undefined;
          if (aUid && aStatus && countedStatuses.has(aStatus)) {
            weeklyCountMap.set(aUid, (weeklyCountMap.get(aUid) ?? 0) + 1);
          }
        }
        weeklyContextAvailable = true; // [R7.2A.2] query 성공 시만 true (UNKNOWN != ZERO)
      } catch (weeklyErr) {
        // 비파괴적 degradation: 후보 조회는 유지, weekly context는 unavailable 처리
        // weeklyContextAvailable은 false 유지 → 클라이언트가 0회로 오표시하지 않음
        console.log(JSON.stringify({event: "weeklyCountQueryError", businessId, weeklyContextAvailable: false, error: String(weeklyErr)}));
      }
    }

    // [R3-C / R7.2A] Client DTO projection — rankGroup/noShow 메타데이터 미노출
    // INTERNAL_RANK_METADATA_EXPOSED = NO / RANKING_USES_WEEKLY_COUNT = NO
    const candidates = rankedWorking.map(({uid, maskedName, city, district, _uData}) => {
      const workTypeStats = _uData.workTypeStats as Record<string, number> | undefined;
      const workTypeCount: number = (targetWorkType != null && workTypeStats != null)
        ? (workTypeStats[targetWorkType] ?? 0)
        : 0;
      const totalWorkDays: number = typeof _uData.totalWorkDays === "number"
        ? _uData.totalWorkDays
        : 0;
      // [R7.2A] 이번 주 이 사업장 실제 근무 횟수 (TARGET_BUSINESS_ONLY)
      const weeklyBusinessCount: number = weeklyCountMap.get(uid) ?? 0;
      // [SYSTEM-INTEGRATION-R2.2] 판단에 쓸 수 있는 profile을 함께 내려준다.
      //
      //   관리자가 후보를 고를 때 가진 정보가 가려진 이름·지역·주간 횟수뿐이라
      //   "왜 이 사람인가"를 판단할 수 없었다. 지원 검토에서 쓰는 것과
      //   **같은 allowlist**를 그대로 쓴다 — 두 목적 모두 이번 근무에 이 사람을
      //   쓸지 판단하는 것이고 권한도 canManageTo로 같다.
      //
      //   callableGetUsersBatch(purpose=applicantReview)를 재사용하지 않은 이유:
      //   그 경로는 요청 uid가 이 사업장과 application 관계를 가질 것을 요구한다
      //   ([P1-UB-01] cross-business 차단). 초대 후보는 아직 지원한 적이 없어
      //   그 관문을 통과할 수 없다. 관계 검증을 느슨하게 만드는 대신, 이미
      //   후보 자격(근무 가능일 등록·지역·블랙리스트·제재)을 통과한 이 자리에서
      //   같은 allowlist로 투영한다.
      const profile: Record<string, unknown> = {};
      for (const [k, v] of Object.entries(_uData)) {
        if (APPLICANT_REVIEW_ALLOWED.has(k)) profile[k] = v;
      }
      // 이름은 후보 목록 정책대로 마스킹된 값만 내보낸다.
      delete profile["name"];
      delete profile["username"];
      delete profile["koreanName"];
      delete profile["legalName"];
      delete profile["phone"];
      delete profile["contactPhone"];
      delete profile["authPhone"];
      profile["name"] = maskedName;

      // profile에는 Timestamp(birthDate·restrictedUntil 등)가 섞여 있다.
      // callable 응답은 순수 JSON이어야 하므로 다른 reader와 같은 직렬화를 거친다.
      return {uid, maskedName, city, district, workTypeCount, totalWorkDays,
        weeklyBusinessCount, profile: serializeFirestoreData(profile)};
    });

    // [R3-A1/R3-A2/R3-B] Structured observability log — PII 없음
    console.log(JSON.stringify({
      event: "candidatePoolStats",
      poolCount,
      pageFetchedCount: avDocs.length,
      pageEligibleCount: candidates.length,
      pageSize,
      hasMore,
      retrievalMode,
      poolComplete,
      rankingApplied,
      ...(rankingApplied ? {groupCounts} : {}),
      elapsedMs: Date.now() - fnStartMs,
    }));

    return {
      candidates,
      hasMore,
      nextCursor,
      totalFound: candidates.length,
      poolComplete,
      weeklyContextAvailable, // [R7.2A.2] true=query 성공 / false=실패or미실행
    };
  }
);
