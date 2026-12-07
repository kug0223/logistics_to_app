// posting/shared.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError} from "firebase-functions/v2/https";
import {Timestamp, type Firestore} from "firebase-admin/firestore";
import * as admin from "firebase-admin";
import {_isConflictShortTerm} from "../common/application";
import {srvActualWorkAttendanceRefs, srvActualWorkReasonOf} from "../common/attendance";
import {db} from "../common/firebase";
import {
  NOTIF_JOB_COL,
  srvActivationGeneration,
  srvNotificationJobDoc,
  srvPersistNotificationWithId,
} from "../common/notify";
import {CONFIRMED_STATUSES} from "../common/statuses";
import {parseStrictHhmmInput, srvIsScheduledShiftEqual, SRV_SHIFT_TIME_INVALID} from "../common/kst";
import {authorizeBusinessInTx} from "../common/guard";

// [SYSTEM-INTEGRATION-POSTING-E2E] 대기 상태 그룹.
//
//   `[Phase 8.1E.2A]` 이후 초대(INVITED)도 자리를 잡아 두는 대기다 —
//   invite writer가 pendingCount를 +1 하고, 만료·수락이 -1 한다.
//   그런데 절대값으로 다시 세는 경로는 `status == "PENDING"`만 세고 있었다.
//   지원서가 하나라도 쓰이면 그 경로가 돌아 미수락 초대가 대기 수에서
//   사라졌다(실측: 실제 1 · slot 0 · workDetailCounts 3 — 한 화면 안에서
//   서로 다른 숫자). 세는 곳이 여럿이면 정의는 하나여야 한다.
const PENDING_STATUSES = ["PENDING", "INVITED"];

/** [ARCHIVE-CASCADE-PAGINATION] 운영 종료 사업장의 모집 재개 거절 문구. */
const ARCHIVE_REOPEN_MESSAGE =
  "운영을 종료한 사업장의 공고는 다시 열 수 없습니다.";

/**
 * 그룹 마스터 상태 동기화
 * @param {Firestore} firestore - Firestore 인스턴스
 * @param {string} groupId - 그룹 ID
 */
async function syncGroupMasterStatus(
  firestore: Firestore,
  groupId: string
): Promise<void> {
  try {
    // [PERF-M14] tos 쿼리 + groups 읽기 병렬 조회 (2 RTT → 1 RTT)
    const groupDocRef = firestore.collection("groups").doc(groupId);
    const [groupSnapshot, groupDoc] = await Promise.all([
      firestore.collection("tos").where("groupId", "==", groupId).get(),
      groupDocRef.get(),
    ]);

    if (groupSnapshot.empty) return;

    const masterDoc = groupSnapshot.docs.find(
      (doc) => doc.data().isGroupMaster === true
    );

    if (!masterDoc) {
      console.log(`    ⚠️ 그룹 마스터 없음: ${groupId}`);
      return;
    }

    const masterData = masterDoc.data();

    if (masterData.isManualClosed === true) return;

    const hasActiveTO = groupSnapshot.docs.some((doc) => {
      const data = doc.data();
      return data.isGroupMaster !== true && data.status === "ACTIVE";
    });

    const allScheduled = groupSnapshot.docs
      .filter((doc) => doc.data().isGroupMaster !== true)
      .every((doc) => {
        const data = doc.data();
        return data.isPublished === false;
      });

    const currentStatus = masterData.status;
    let newStatus: string;

    if (hasActiveTO) {
      newStatus = "ACTIVE";
    } else if (allScheduled) {
      newStatus = "SCHEDULED";
    } else {
      newStatus = "CLOSED";
    }

    const now = Timestamp.now();
    const updateData: Record<string, unknown> = {
      status: newStatus,
      statusUpdatedAt: now,
    };

    if (newStatus === "CLOSED") {
      updateData.closedAt = now;
      updateData.closedReason = "ALL_CHILDREN_CLOSED";
    }

    // tos 컬렉션 마스터 TO 업데이트
    if (currentStatus !== newStatus) {
      await masterDoc.ref.update(updateData);
      console.log(
        `    ✓ 그룹 마스터 ${masterDoc.id}: ${currentStatus} → ${newStatus}`
      );
    }

    // groups 컬렉션은 독립적으로 비교해서 업데이트 (tos와 groups가 불일치한 기존 데이터 보정)
    if (groupDoc.exists && groupDoc.data()?.status !== newStatus) {
      await groupDocRef.update(updateData);
      console.log(
        `    ✓ groups 컬렉션 ${groupId}: ${groupDoc.data()?.status} → ${newStatus}`
      );
    }
  } catch (error) {
    console.error(`❌ 그룹 마스터 동기화 실패 (${groupId}):`, error);
  }
}

// ── [QUOTA-HELPER] canonical active-quota predicate ────────────────────────────────
// 하나의 TO 문서가 active-quota를 소비하는지 결정하는 순수 함수.
// 조건: isDeleted !== true  AND  논리적으로 만료되지 않음
// - isDeleted 필드가 absent인 문서는 비삭제로 취급 (TO 생성 시 필드 미초기화 상태 대응)
// - CONTRACT: postingExpiryDate 만료 여부만 검사
// - FLEX / 기타: applicationDeadline 또는 postingExpiryDate 중 하나라도 만료 시 제외
// - isPublished 필터 미포함 (status 기반 quota 의미와 일치, soft-delete는 isDeleted로 처리)
// 사용처: callableCreateTO, callablePublishTO, callableUpdateTO(reopen),
//         callableReopenSlots, processScheduledPublish
function isEffectiveActiveTOForQuota(
  data: FirebaseFirestore.DocumentData,
  nowMs: number,
): boolean {
  // soft-deleted TO는 quota 소비 불가
  if (data.isDeleted === true) return false;
  const toType = data.type as string | undefined;
  const dl = (data.applicationDeadline as admin.firestore.Timestamp | undefined)?.toMillis?.();
  const pe = (data.postingExpiryDate as admin.firestore.Timestamp | undefined)?.toMillis?.();
  if (toType === "contract") {
    // CONTRACT: processTOExpiry와 동일 — postingExpiryDate만 검사
    if (pe != null && pe < nowMs) return false;
  } else {
    // FLEX / 기타: applicationDeadline 또는 postingExpiryDate 만료 시 제외
    if (dl != null && dl < nowMs) return false;
    if (pe != null && pe < nowMs) return false;
  }
  return true;
}

// ── [CAPACITY-STAGE1] postingCapacityScopeKey 파생 인덱스 키 빌더 ──
// 순수 함수(Firestore 접근 없음, await 없음). Stage 1 전용.
// 반환 형식: "ADMIN:<ownerUid>" (미래: "ORG:<orgId>")
// ownerUid 공백 시 fail-closed — 빈 문자열은 절대 저장하지 않음.
function buildPostingCapacityScopeKey(ownerUid: string): string {
  if (!ownerUid) {
    throw new HttpsError(
      "failed-precondition",
      "[CAPACITY-STAGE1] ownerUid가 비어 있습니다. postingCapacityScopeKey를 생성할 수 없습니다.",
    );
  }
  return `ADMIN:${ownerUid}`;
}

// ── [CAPACITY-STAGE3B] TX-safe capacity context resolver ────────────────────
// 트랜잭션 내부에서 사업장 → 오너 User → 한도를 단일 스냅샷으로 해결한다.
// 반환: { scopeKey, ownerUid, activePostingCapacity, capacitySource }
//   capacitySource: "owner_override" | "global_config" | "default"
//
// 사업장 없음           → not-found throw
// ownerId 없음/빈 문자열 → failed-precondition throw
// 오너 User 문서 없음   → failed-precondition("OWNER_USER_NOT_FOUND") — fail-closed
// owner.maxActiveTOs 비정상값 → 경고 후 globalConfig/default 폴백
async function resolvePostingCapacityContextTx(
  tx: admin.firestore.Transaction,
  businessId: string,
): Promise<{
  scopeKey: string;
  ownerUid: string;
  activePostingCapacity: number;
  capacitySource: "owner_override" | "global_config" | "default";
}> {
  const [bizSnap, configSnap] = await Promise.all([
    tx.get(db.collection("businesses").doc(businessId)),
    tx.get(db.collection("settings").doc("app_config")),
  ]);
  if (!bizSnap.exists) {
    throw new HttpsError("not-found", `사업장(${businessId})을 찾을 수 없습니다.`);
  }
  const ownerUid = bizSnap.data()?.ownerId as string | undefined;
  if (!ownerUid) {
    throw new HttpsError(
      "failed-precondition",
      `[CAPACITY-STAGE3B] 사업장(${businessId})에 ownerId가 없습니다.`,
    );
  }

  const ownerSnap = await tx.get(db.collection("users").doc(ownerUid));
  if (!ownerSnap.exists) {
    throw new HttpsError(
      "failed-precondition",
      `[CAPACITY-STAGE3B] OWNER_USER_NOT_FOUND: ${ownerUid}`,
    );
  }

  const scopeKey = buildPostingCapacityScopeKey(ownerUid);

  // 한도 결정: 오너 override → 글로벌 설정 → 기본값 4
  const ownerOverrideRaw = ownerSnap.data()?.maxActiveTOs as unknown;
  let activePostingCapacity = 4;
  let capacitySource: "owner_override" | "global_config" | "default" = "default";

  if (
    typeof ownerOverrideRaw === "number" &&
    Number.isInteger(ownerOverrideRaw) &&
    ownerOverrideRaw >= 1 &&
    ownerOverrideRaw <= 50
  ) {
    activePostingCapacity = ownerOverrideRaw;
    capacitySource = "owner_override";
  } else {
    if (ownerOverrideRaw != null) {
      console.warn(
        `[CAPACITY-STAGE3B] ownerUid=${ownerUid} maxActiveTOs 비정상(${JSON.stringify(ownerOverrideRaw)}) — 글로벌 설정으로 폴백`,
      );
    }
    const globalRaw = configSnap.data()?.maxActiveTOPerBusiness as unknown;
    if (typeof globalRaw === "number" && Number.isInteger(globalRaw) && globalRaw > 0) {
      activePostingCapacity = globalRaw;
      capacitySource = "global_config";
    }
    // else: default 4 유지
  }

  return {scopeKey, ownerUid, activePostingCapacity, capacitySource};
}

// ── [CAPACITY-STAGE3B] TX-safe owner-scope active count ─────────────────────
// postingCapacityScopeKey 기준으로 오너 전체 scope의 유효 활성 공고 수를 TX 내에서 조회.
// .limit() 없음 — 유효 TO를 완전 조회 후 isEffectiveActiveTOForQuota in-memory 필터 적용.
async function getEffectiveActivePostingCountTx(
  tx: admin.firestore.Transaction,
  scopeKey: string,
  nowMs: number,
): Promise<number> {
  const snap = await tx.get(
    db
      .collection("tos")
      .where("postingCapacityScopeKey", "==", scopeKey)
      .where("status", "in", ["ACTIVE", "FULL"]),
  );
  return snap.docs.filter((doc) => isEffectiveActiveTOForQuota(doc.data(), nowMs)).length;
}

/** [R6.5] workDetail 안에서 Firestore Timestamp 로 저장돼야 하는 날짜 필드. */
const WD_TIMESTAMP_FIELDS = [
  "applicationDeadline", "closedAt", "emergencyOpenedAt",
];

/**
 * [R6.5] 날짜 필드의 canonical 정규화.
 *
 *   저장 타입은 Firestore Timestamp 다 — reader 가 .toDate()/.toMillis() 를
 *   부르고 범위 쿼리(where "<=" now)도 그 타입을 전제한다.
 *   클라이언트는 _sanitizeForCF 가 모든 Timestamp 를 밀리초 숫자로 바꿔 보낸다.
 *
 *   이전에는 writer 들이 하나같이 "숫자면 바꾸고 아니면 그대로 둔다" 였다.
 *   그래서 map·문자열·배열이 그대로 저장됐고, 잘못됐다는 사실은 한참 뒤
 *   지원 시점에 wdDeadlineTs.toDate is not a function → INTERNAL 로 터졌다.
 *   쓰는 사람이 고칠 수 있는 입력 오류를 내부 오류로 만들지 않는다.
 *
 *   없음(undefined)과 명시적 없음(null)은 그대로 둔다 — 마감 없는 공고는
 *   정상이다. 잘못된 타입만 거절한다. 둘을 같은 것으로 취급하지 않는다.
 *
 * @param {unknown} v 입력값
 * @param {string} label 오류 메시지에 쓸 필드 이름
 * @return {admin.firestore.Timestamp | null | undefined} 정규화 결과
 */
function srvNormalizeTimestampField(
  v: unknown, label: string
): admin.firestore.Timestamp | null | undefined {
  if (v === undefined) return undefined;
  if (v === null) return null;
  if (v instanceof admin.firestore.Timestamp) return v;
  if (typeof v === "number" && Number.isFinite(v)) {
    return admin.firestore.Timestamp.fromMillis(v);
  }
  throw new HttpsError(
    "invalid-argument",
    `${label}의 형식이 올바르지 않습니다. 날짜는 밀리초 숫자로 보내주세요.`
  );
}

/**
 * [R6.5] workDetail 배열의 날짜 필드를 정규화한 새 배열.
 *   원본을 바꾸지 않는다. 하나라도 형식이 틀리면 전체를 거절한다 —
 *   일부만 저장돼 절반 맞는 공고가 남지 않게 한다.
 *
 * @param {unknown} wds workDetail 배열
 * @return {Record<string, unknown>[]} 정규화된 배열
 */
function srvNormalizeWorkDetailTimestamps(
  wds: unknown
): Record<string, unknown>[] {
  if (!Array.isArray(wds)) return [];
  return (wds as Record<string, unknown>[]).map((wd) => {
    if (!wd || typeof wd !== "object") return wd;
    const out: Record<string, unknown> = {...wd};
    for (const f of WD_TIMESTAMP_FIELDS) {
      if (!(f in out)) continue;
      const norm = srvNormalizeTimestampField(out[f], f);
      if (norm === undefined) delete out[f];
      else out[f] = norm;
    }
    return out;
  });
}

/**
 * [J08] 공고·슬롯 생성/수정 요청의 업무 시각 입력 경계 — 값이 있으면 엄격 'HH:MM'.
 *   startTime 00:00–23:59 · endTime 00:00–23:59 또는 '24:00'(종료 자정 — 회차 reader kstShiftSpanMs 가 이미 받는 값).
 *   없는 필드(undefined)는 여기서 요구하지 않는다(필수 여부는 기존 검사 그대로). 저장값 reader 는 바꾸지 않는다.
 * @param {unknown} wds workDetail 배열
 */
function srvAssertWorkDetailTimesStrict(wds: unknown): void {
  if (!Array.isArray(wds)) return;
  for (const wd of wds as Record<string, unknown>[]) {
    if (!wd || typeof wd !== "object") continue;
    for (const [f, allow24End] of [["startTime", false], ["endTime", true]] as const) {
      if (!(f in wd) || wd[f] === undefined) continue;
      if (parseStrictHhmmInput(wd[f], allow24End) === null) {
        throw new HttpsError("invalid-argument",
          "업무 시작·종료 시간은 HH:MM(예: 09:00) 형식이어야 합니다.",
          // 시작 사유는 기존 슬롯 계약(WORK_START_TIME_INVALID · n1_dl296 T10)을 그대로 쓴다.
          {code: f === "startTime" ? "WORK_START_TIME_INVALID" : "WORK_END_TIME_INVALID", field: f});
      }
    }
    // [B5 · 12-07 invalid] 시작 == 종료 회차는 24시간·0분 근무가 아니라 유효하지 않은 회차 — 새 입력·수정에서 거절한다
    //   (TO 생성/수정 · 슬롯 단건/일괄 · flex 가 모두 이 경계를 지난다 · 출근 거절과 같은 코드). 한쪽만 온 수정은 여기서 판정하지 않는다.
    if (srvIsScheduledShiftEqual(wd["startTime"], wd["endTime"])) {
      throw new HttpsError("invalid-argument",
        "업무 시작 시간과 종료 시간이 같을 수 없습니다.",
        {code: SRV_SHIFT_TIME_INVALID, field: "endTime"});
    }
  }
}

function srvAssertUniqueWorkDetailIds(wds: unknown[]): void {
  const ids = (wds as Record<string, unknown>[]).map(
    (d) => `${d["workType"]}_${d["startTime"]}_${d["endTime"]}`
  );
  if (new Set(ids).size !== ids.length) {
    throw new HttpsError(
      "invalid-argument",
      "같은 업무 유형과 근무 시간의 업무가 중복되었습니다. 각 업무의 조합은 고유해야 합니다."
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// [Phase 8.1C] _dispatchToMatchNotifications
// JOB→WORKER 방향 매칭 알림 내부 dispatch.
//
// ACTIVE TO에 슬롯이 생성·공개·시간 변경될 때, 해당 날짜+도시를 가능일로 등록한
// 근로자 중 조건에 맞는 사람에게 toMatch 알림을 1회 전송.
//
// 설계 원칙:
//   • 호출자(callableCreateFlexSlots 등)에서 try-catch로 감싸 알림 실패가
//     슬롯 생성/공개를 막지 않도록 한다 (best-effort).
//   • 알림 doc ID = toMatch_{toId} (deterministic). create() 시 ALREADY_EXISTS
//     (gRPC code 6)이면 silent skip → 동일 TO에 1회만 발송 보장.
//   • 실제 FCM 발송은 기존 onNotificationCreated 트리거가 담당.
//   • worker_availability 쿼리는 PAGE_SIZE 단위로 페이지네이션.
// ─────────────────────────────────────────────────────────────────────────────
interface _ToMatchSlot {
  dateKey: string;   // "YYYY-MM-DD"
  workDetails: Array<{
    workType: string;
    startTime: string;
    endTime: string;
    requiredCount: number;
    confirmedCount: number;
  }>;
}

async function _dispatchToMatchNotifications(
  toId: string,
  businessId: string,
  businessCity: string,
  businessName: string,
  slots: _ToMatchSlot[]
): Promise<{created: number; skipped: number; suppressed: number; failed: number}> {
  // [L56] 결과 수 — 작업(outbox)이 부분 실패를 재시도·관측할 수 있게(기존 호출부는 반환값을 쓰지 않는다).
  const tm = {created: 0, skipped: 0, suppressed: 0, failed: 0};
  if (!slots.length || !businessCity) return tm;

  const PAGE_SIZE = 100;
  // Firestore whereIn 한 쿼리당 최대 30개 (Admin SDK 제약)
  const WHEREIN_CHUNK = 30;

  // [OPT-A] same-TO application 사전 쿼리 — dispatch 전체에 걸쳐 1회 실행.
  // ANY status 포함 → 과거 취소/거절 이력도 제외 (spec: "same TO Application 없음").
  // toId는 단일 필드 → Firestore 자동 인덱스 대상, 별도 수동 인덱스 불필요.
  const toAppSnap = await db.collection("applications")
    .where("toId", "==", toId)
    .get();
  const existingApplicationUids = new Set<string>(
    toAppSnap.docs
      .map(d => d.data().uid as string | undefined)
      .filter((u): u is string => typeof u === "string" && u.length > 0)
  );

  // 날짜별 그룹핑 — 여러 슬롯이 같은 날짜를 공유할 때 workDetails 합산
  const byDate = new Map<string, _ToMatchSlot["workDetails"]>();
  for (const slot of slots) {
    const existing = byDate.get(slot.dateKey) ?? [];
    byDate.set(slot.dateKey, [...existing, ...slot.workDetails]);
  }

  for (const [dateKey, allWDs] of byDate) {
    // capacity 체크: confirmed < required 인 workDetail만 후보
    const eligibleWDs = allWDs.filter(wd => wd.confirmedCount < wd.requiredCount);
    if (eligibleWDs.length === 0) continue;

    // "YYYY-MM-DD" → KST 자정 UTC ms (Dart Timestamp 저장 방식과 동일)
    const [ky, km, kd] = dateKey.split("-").map(Number);
    const workDateMs = Date.UTC(ky, km - 1, kd, -9, 0);

    // 알림 body용 날짜 레이블 (예: "8월 30일")
    const dateLabel = `${km}월 ${kd}일`;

    let lastDoc: admin.firestore.DocumentSnapshot | null = null;
    let hasMore = true;

    while (hasMore) {
      // worker_availability에서 city + date 교집합 쿼리
      let avQuery: admin.firestore.Query = db
        .collection("worker_availability")
        .where("city", "==", businessCity)
        .where("dates", "array-contains", dateKey)
        .limit(PAGE_SIZE);
      if (lastDoc) avQuery = avQuery.startAfter(lastDoc);

      const avSnap = await avQuery.get();
      hasMore = avSnap.docs.length === PAGE_SIZE;
      if (!avSnap.empty) lastDoc = avSnap.docs[avSnap.docs.length - 1];
      if (avSnap.empty) break;

      // users batch read (최대 PAGE_SIZE명, Firestore getAll 허용 범위 내)
      const uids = avSnap.docs.map(d => d.id);
      const userRefs = uids.map(uid => db.collection("users").doc(uid));
      const userSnaps = await db.getAll(...userRefs);

      // [OPT-B] 이 페이지 uid들의 CONFIRMED/CONTRACT_PENDING apps 배치 조회.
      // Firestore 복수 in 제약으로 uid만 whereIn, status는 메모리에서 필터.
      // WHEREIN_CHUNK=30: 100명 페이지 → 4회 쿼리 (개별 100회 대비 대폭 감소).
      const confirmedAppsByUid = new Map<string, FirebaseFirestore.DocumentData[]>();
      for (let ci = 0; ci < uids.length; ci += WHEREIN_CHUNK) {
        const chunk = uids.slice(ci, ci + WHEREIN_CHUNK);
        const chunkSnap = await db.collection("applications")
          .where("uid", "in", chunk)
          .get();
        for (const doc of chunkSnap.docs) {
          const d = doc.data();
          const s = d.status as string | undefined;
          if (s !== "CONFIRMED" && s !== "CONTRACT_PENDING") continue;
          const u = d.uid as string | undefined;
          if (!u) continue;
          if (!confirmedAppsByUid.has(u)) confirmedAppsByUid.set(u, []);
          confirmedAppsByUid.get(u)!.push(d);
        }
      }

      for (let i = 0; i < uids.length; i++) {
        const uid = uids[i];
        const uSnap = userSnaps[i];
        if (!uSnap.exists) continue;
        const ud = uSnap.data()!;

        // USER 자격 체크
        if (ud.role !== "USER") continue; // srv-common-ok: 알림 대상 자격(근로자 역할) — 호출자 인가 아님
        if (ud.accountStatus !== "active") continue;
        if (ud.isBlacklisted === true) continue;

        // [OPT-A] 같은 TO 지원 이력 — 사전 쿼리 결과 메모리 룩업
        if (existingApplicationUids.has(uid)) continue;

        // [OPT-B] 시간 충돌 체크용 CONFIRMED/CONTRACT_PENDING — 배치 쿼리 결과 메모리 룩업
        const confirmedApps = confirmedAppsByUid.get(uid) ?? [];

        // eligibleWDs 중 시간 충돌 없는 것이 1개라도 있어야 match
        const hasEligible = eligibleWDs.some(wd =>
          !confirmedApps.some(app =>
            _isConflictShortTerm(app as Record<string, unknown>, workDateMs, wd.startTime, wd.endTime)
          )
        );
        if (!hasEligible) continue;

        // 알림 생성 — deterministic ID, create() semantics (ALREADY_EXISTS = silent skip)
        try {
          const pr = await srvPersistNotificationWithId(uid, `toMatch_${toId}`, {
            userId: uid,
            type: "toMatch",
            title: "근무 가능한 날에 새 일자리가 있어요",
            body: `${dateLabel} · ${businessName}에서 확인해보세요.`,
            data: {
              toId,
              businessId,
              businessName,
              screen: "toMatch",
            },
            isRead: false,
            category: "personal",
            importance: "reminderInfo",
            createdAt: admin.firestore.FieldValue.serverTimestamp(),
            fcmSent: false,
          });
          if (pr.created) {
            tm.created++;
            console.log(`✅ [toMatch] 알림 생성: uid=${uid}, toId=${toId}, date=${dateKey}`);
          } else {
            tm.suppressed++; // 탈퇴 진행 중 등 barrier — 쓰지 않음
          }
        } catch (createErr: unknown) {
          const err = createErr as {code?: number};
          if (err?.code === 6) {
            // ALREADY_EXISTS — 이미 알림 받은 사용자 → silent skip
            tm.skipped++;
            continue;
          }
          // 개별 실패는 전체 dispatch 중단 없이 로그만 — [L56] 수는 남긴다(작업이 재시도한다).
          tm.failed++;
          console.error(`⚠️ [toMatch] 알림 생성 실패: uid=${uid}, toId=${toId}:`, createErr);
        }
      }
    }
  }
  return tm;
}


// ── [8.1E.1] workDetail capacity helpers ─────────────────────────────────────

/**
 * workDetail용 immutable ID 생성 — Firestore auto-ID 방식 (20자 alphanumeric)
 * 슬롯 내 workDetails[] 각 원소에 영구 저장. 생성 후 변경 금지.
 */
function generateWdId(): string {
  return db.collection("_").doc().id;
}

/**
 * callableCreateFlexSlots 본문 — 동작은 이전과 같다(래퍼만 바뀌었다).
 *
 * @param {CallableRequest} request 요청
 * @return {Promise<{slotCount: number}>} 만든 슬롯 수
 */
/**
 * [AUD-1 A4] 정원(requiredCount)은 1–999 정수만 — 생성·수정(SINGLE·BATCH) 공용.
 *   예전: 생성은 검사 0 · 수정은 '1 미만'만 — "3"(문자열 비교 false)·1.5·Infinity·0 이 저장됐고, 0 이하는 확정 정원 판정
 *   `req > 0 && conf >= req` 를 거짓으로 만들어 정원 무제한이 됐다(문자열은 합계를 이어 붙였다).
 */
const SRV_REQUIRED_COUNT_MAX = 999;
function srvAssertValidRequiredCount(v: unknown, label: string): number {
  if (typeof v !== "number" || !Number.isInteger(v) || v < 1 || v > SRV_REQUIRED_COUNT_MAX) {
    throw new HttpsError("invalid-argument", `'${label}' 업무의 필요 인원은 1–${SRV_REQUIRED_COUNT_MAX}명 정수여야 합니다.`,
      {code: "REQUIRED_COUNT_INVALID"});
  }
  return v;
}

/**
 * TO 카운터 재계산 — 모든 읽기를 병렬로, 쓰기를 1번 배치로 처리
 *
 * [비용 특이사항]
 * - contract TO(slotId 없음): count() 2번 + 쓰기 1번
 * - flex TO(slotId 있음):    count() (4 + workType수 × 2)번 + 문서 읽기 1번 + 배치 쓰기 1번
 *   workType이 늘어날수록 Firestore 읽기 비용 증가. 현재 슬롯당 최대 5~6가지 업무 가정.
 *
 * [설계 결정] 낙관적 카운터 + CF 교정 이중 구조
 *   앱: FieldValue.increment(±1)으로 즉각 UI 반영 (낙관적 업데이트)
 *   CF: count()로 절대값 덮어쓰기 → 앱 증감 실패·경쟁 조건 모두 자동 교정
 *
 * [특이사항] workTypeConfirmedCounts (TO 문서, contract TO 전용):
 *   TO 문서의 workDetails 배열에서 workType 목록을 읽어 count() 재계산.
 *   flex TO의 workTypeCounts(슬롯 문서)와 달리 slotAppsRef가 없으므로 appsRef(toId 기준)로 집계.
 *   인덱스: applications[toId + selectedWorkType + status] 필요.
 */
/** [R5.3D.1] 상태 재계산이 건드리면 안 되는 상태 — 사람이 정한 것들. */
const IMMUTABLE_TO_STATUSES = ["CLOSED", "EXPIRED", "SCHEDULED", "DRAFT"];

/**
 * [CROSS-DOMAIN-R5.3D.1] TO status 재계산 — **커밋 시점의 상태로** 판정한다.
 *
 * 이전에는 집계 시작 때 읽은 스냅샷의 status로 `IMMUTABLE_TO_STATUSES`를
 * 판정하고, 그 결론을 뒤에 batch로 썼다. 그 사이에 관리자가 공고를 마감하면
 * 배치가 마감을 **ACTIVE로 되돌렸다**.
 *
 *   관리자가 마감 → 같은 순간 누군가 지원·취소 → 트리거가 옛 ACTIVE를 읽음
 *   → 집계 → `status: ACTIVE` 커밋 → **마감이 조용히 풀린다**
 *
 * DEV 실측: `status: CLOSED` 쓰기 직후 읽으면 `ACTIVE`가 나왔고, 마감된
 * 공고에 제안이 200으로 통과했다(6회 중 2회).
 *
 * 카운터는 절대값이라 늦게 써도 수렴하지만 status는 **사람이 내린 결정**이다.
 * 그래서 이것만 트랜잭션으로 옮겨, 커밋하는 순간의 status를 다시 보고
 * 그때도 재계산 대상일 때만 쓴다.
 *
 * @param {FirebaseFirestore.DocumentReference} toRef 공고
 * @param {number} totalRequired 필요 인원
 * @param {number} confirmedCnt 확정 좌석 수
 * @return {Promise<void>}
 */
async function srvSyncToStatusSafely(
  toRef: FirebaseFirestore.DocumentReference,
  totalRequired: number,
  confirmedCnt: number,
  // [INVITE-CAPACITY] 슬롯 공고는 합계가 아니라 슬롯 상태에서 판정한 값을 준다.
  fullFromSlots?: boolean
): Promise<void> {
  try {
    await db.runTransaction(async (tx) => {
      const fresh = await tx.get(toRef);
      if (!fresh.exists) return;
      const cur = (fresh.data()?.status as string | undefined) ?? "";
      // 지금 이 순간 사람이 정한 상태라면 손대지 않는다.
      if (IMMUTABLE_TO_STATUSES.includes(cur)) return;
      const isFull = fullFromSlots !== undefined ?
        fullFromSlots :
        totalRequired > 0 && confirmedCnt >= totalRequired;
      const next = isFull ? "FULL" : "ACTIVE";
      if (cur === next) return;
      tx.update(toRef, {status: next});
    });
  } catch (e) {
    // 상태 교정 실패가 카운터 재계산을 되돌리지 않는다 — 다음 쓰기가 다시 본다.
    console.warn(`[syncTOStats] status 교정 실패 — ${toRef.id}:`, e);
  }
}

/**
 * [INVITE-CAPACITY] 슬롯 공고의 FULL — **슬롯 상태에서** 파생한다.
 *
 *   공고 합계(totalConfirmed >= totalRequired)로 정하면 두 값의 모집단이
 *   다르다: totalRequired 는 만료된 업무의 필요 인원을 뺀 값이고(TO-M-06),
 *   totalConfirmed 는 모든 날짜의 좌석을 센다. 그래서
 *     닫힌 날 확정 2/2(필요 인원 차감) + 열린 날 0/2  →  2 >= 2  →  FULL
 *   이 되어 열린 날의 지원·초대가 `마감`으로 막혔다.
 *
 *   슬롯 status(open/full)는 카운터를 센 tx(srvSyncSlotCountersTx)가 주인이다.
 *   FULL ⇔ 활성 슬롯(open|full)이 있고 그중 open 이 하나도 없다.
 *   수동 마감 슬롯은 status closed 라 빠진다. 모르면(조회 실패) FULL 이 아니다 —
 *   이 값은 관문이 아니라 표시·발견 신호이고, 좌석은 단위 가드가 지킨다.
 *
 * @param {FirebaseFirestore.DocumentReference} toRef 공고
 * @return {Promise<boolean>} FULL 이면 true
 */
async function srvFlexToFullFromSlots(
  toRef: FirebaseFirestore.DocumentReference
): Promise<boolean> {
  const slotsRef = toRef.collection("slots");
  const [open, full] = await Promise.all([
    slotsRef.where("status", "==", "open").count().get(),
    slotsRef.where("status", "==", "full").count().get(),
  ]);
  return open.data().count === 0 && full.data().count > 0;
}

/**
 * [R9] 두 Timestamp 비교 — a 가 b 보다 같거나 나중인가.
 *
 * @param {FirebaseFirestore.Timestamp} a 왼쪽
 * @param {FirebaseFirestore.Timestamp} b 오른쪽
 * @return {boolean} a >= b
 */
function srvTsAtLeast(
  a: FirebaseFirestore.Timestamp,
  b: FirebaseFirestore.Timestamp
): boolean {
  if (a.seconds !== b.seconds) return a.seconds > b.seconds;
  return a.nanoseconds >= b.nanoseconds;
}
// ── [MW-52 · SERVER-MERGE-1] 공고 쪽 helper 셋 — DEV 11-03 .75 배포판(PUB d5978832 · USWD c0d6d6c4 · REOPEN 6e4d0671 ·
//   APPROVE ca3e2bae · CONFIRM aea2677f, 모두 c73/cand JS)의 식을 이름 그대로 옮기고 타입만 붙였다. 위 [SRV75] 주석의
//   '공고 쪽 정합은 별도 셀'이 이 병합이다.
function srvThrowMinWage52(viol: Array<{date: string; workType: unknown; reason: string}>, suffix?: string): void {
  if (!viol.length) return;
  const head = `${viol[0].date}${viol[0].workType ? " " + viol[0].workType : ""}: ${viol[0].reason}`;
  throw new HttpsError("failed-precondition", head + (viol.length > 1 ? ` 외 ${viol.length - 1}건` : "") + (suffix ?? ""),
    {code: "MIN_WAGE_BELOW", items: viol.slice(0, 20)});
}
// 슬롯 문서 → 판정 입력. includeClosed=false 면 마감 슬롯은 모집이 아니므로 뺀다. 날짜 없는 슬롯은 판정 대상이 아니다(기존 자료).
function srvSlotEntries52(
  docs: FirebaseFirestore.DocumentSnapshot[], includeClosed: boolean
): Array<{dateMs: number; wd: FirebaseFirestore.DocumentData}> {
  return docs.filter((s) => s.exists && (includeClosed || s.get("status") !== "closed")).flatMap((s) => {
    const d = s.get("date");
    if (!d || typeof d.toMillis !== "function") return [];
    return ((s.get("workDetails") ?? []) as FirebaseFirestore.DocumentData[]).map((wd) => ({dateMs: d.toMillis() as number, wd}));
  });
}

/**
 * [L57 r5 · 판정291 B7] 업무유형 목록을 **요청(또는 거래 attempt) 안에서 한 번만** 읽는 로더.
 *   같은 요청의 이름 검증(assertWorkTypesInBusiness)과 id 결합(srvBindWorkTypeIds)이 따로 읽던 것을 합친다.
 *   지연 1회 · invocation 간 캐시 0. 읽기가 실패하면 기억하지 않는다(다음 호출이 다시 읽는다 — 예전과 같은 실패 의미).
 *   거래 안 호출부는 attempt 마다 새로 만든다(재시도가 옛 목록을 쓰지 않게).
 */
type SrvWorkTypeCatalog = () => Promise<Map<string, FirebaseFirestore.DocumentData>>;
function srvWorkTypeCatalog(businessId: string): SrvWorkTypeCatalog {
  let p: Promise<Map<string, FirebaseFirestore.DocumentData>> | null = null;
  return () => {
    if (!p) {
      const mine = (async () => {
        const snap = await db.collection("businesses").doc(businessId).collection("workTypes").get();
        return new Map(snap.docs.map((d) => [d.id, d.data()]));
      })();
      p = mine;
      mine.catch(() => { if (p === mine) p = null; });
    }
    return p;
  };
}

// [WORKTYPE-SCOPE] 제출된 workType 이름이 해당 business의 active workType에 속하는지 검증
// - 신규/변경 workType만 전달할 것 (기존 unchanged historical workType regression 방지는 caller 책임)
// - SUPER_ADMIN 면제는 caller 측에서 처리
// - [L57 r5] catalog 를 받으면 같은 요청의 목록을 쓴다(활성 = isActive === true · Firestore `== true` 와 같은 뜻)
async function assertWorkTypesInBusiness(
  businessId: string,
  workTypeNames: string[],
  catalog?: SrvWorkTypeCatalog,
): Promise<void> {
  if (workTypeNames.length === 0) return;
  const uniqueNames = [...new Set(workTypeNames)];
  const validNames = catalog ?
    new Set([...(await catalog()).values()]
      .filter((d) => d["isActive"] === true).map((d) => d["name"] as string)) :
    new Set((await db
      .collection("businesses").doc(businessId)
      .collection("workTypes")
      .where("isActive", "==", true)
      .get()).docs.map((d) => d.data().name as string));
  for (const name of uniqueNames) {
    if (!validNames.has(name)) {
      throw new HttpsError(
        "invalid-argument",
        `업무 유형 '${name}'은(는) 해당 사업장에 등록되지 않은 업무입니다.`
      );
    }
  }
}

/**
 * [WORKTYPE-IDENTITY] 공고·슬롯 근무(workDetails)에 업무유형 문서 id 를 남긴다.
 *
 * 업무 안내(설명·사진)는 이 id 로 **최신본**을 읽는다 — 이름으로 찾으면 같은 이름을 다시 쓴 다른
 * 업무의 안내가 옛 공고에 붙는다. 업무명·아이콘·임금·시간은 여전히 근무의 저장본이다.
 *
 *   · 기존 근무(같은 workType_start_end 가 oldWds 에 있다) — 저장된 id 를 그대로 둔다. 클라이언트가
 *     바꾸거나 지우거나, id 없는 레거시 근무에 새로 붙이지 못한다(레거시 연결은 이름만으로 확정하지 않는다).
 *   · 새 근무 — 클라이언트가 보낸 id 는 이 사업장 문서이고 이름이 같아야 하며(슈퍼관리자가 아니면) 활성
 *     이어야 한다. 안 보냈으면(구 앱) **지금 활성인 같은 이름 문서가 정확히 하나일 때만** 그 id 를 찍는다 —
 *     그 순간 assertWorkTypesInBusiness 가 같은 이름을 활성으로 확인한 바로 그 문서다. 둘 이상이면 찍지 않는다.
 *
 * newWds 를 제자리에서 고친다.
 * @param {string} businessId 사업장 id
 * @param {Record<string, unknown>[]} newWds 쓰려는 근무 목록
 * @param {Record<string, unknown>[]} oldWds 지금 저장된 근무 목록(생성이면 [])
 * @param {boolean} isSuperAdmin 활성 검증 면제
 * @return {Promise<void>} 위반이면 throw
 */
async function srvBindWorkTypeIds(
  businessId: string,
  newWds: Record<string, unknown>[],
  oldWds: Record<string, unknown>[],
  isSuperAdmin: boolean,
  catalog?: SrvWorkTypeCatalog,
): Promise<void> {
  if (!Array.isArray(newWds) || newWds.length === 0) return;
  const key = (wd: Record<string, unknown>) => `${wd["workType"]}_${wd["startTime"]}_${wd["endTime"]}`;
  const oldByKey = new Map<string, Record<string, unknown>>();
  for (const o of Array.isArray(oldWds) ? oldWds : []) if (o && typeof o === "object") oldByKey.set(key(o), o);
  let docs: Map<string, FirebaseFirestore.DocumentData> | null = null;
  const load = async () => {
    if (docs) return docs;
    if (catalog) { docs = await catalog(); return docs; } // [L57 r5] 같은 요청의 목록
    const snap = await db.collection("businesses").doc(businessId).collection("workTypes").get();
    docs = new Map(snap.docs.map((d) => [d.id, d.data()]));
    return docs;
  };
  for (const wd of newWds) {
    if (!wd || typeof wd !== "object") continue;
    const old = oldByKey.get(key(wd));
    if (old) {
      if (typeof old["workTypeId"] === "string" && old["workTypeId"]) wd["workTypeId"] = old["workTypeId"];
      else delete wd["workTypeId"];
      continue;
    }
    const sent = wd["workTypeId"];
    const all = await load();
    if (typeof sent === "string" && sent.length > 0) {
      const d = all.get(sent);
      if (!d || d["name"] !== wd["workType"] || (!isSuperAdmin && d["isActive"] !== true)) {
        throw new HttpsError("invalid-argument",
          `업무 유형 '${String(wd["workType"])}'을(를) 이 사업장에서 확인할 수 없습니다.`,
          {code: "WORKTYPE_ID_MISMATCH"});
      }
      continue;
    }
    delete wd["workTypeId"];
    const same = [...all.entries()].filter(([, d]) => d["isActive"] === true && d["name"] === wd["workType"]);
    if (same.length === 1) wd["workTypeId"] = same[0][0];
  }
}

// ── [POSTING-V2-01C.1] 삭제 관계 guard ───────────────────────────────────────
//
// 정책(MODEL B): 공고/날짜에 외부 관계가 **한 번도** 생기지 않았을 때만 삭제할 수 있다.
// 관계가 생긴 뒤에는 삭제가 아니라 모집 마감(callableCloseTOManually /
// callableCloseSlots)으로 운영하고 기록은 남긴다.
//
// status allowlist를 쓰지 않는 이유:
//   REJECTED / CANCELED / AUTO_CANCELED / EXPIRED 도 "이 사람과 이 공고가 한 번
//   연결됐다"는 기록이다. 그리고 삭제 안전성이 application status enum의 변화에
//   의존하면, 새 status가 추가될 때마다 guard에 구멍이 생긴다.
//   → application 문서의 **존재 자체**가 canonical 기준이다.
//
// attendance / schedule_change_requests 를 직접 질의하지 않는 이유:
//   두 컬렉션 모두 toId·slotId 필드가 없고 applicationId로만 공고에 연결된다.
//   (attendance 문서 id = `${applicationId}_${yyyyMMdd}`)
//   즉 application 없이는 생성될 수 없고, 이 프로젝트의 어떤 경로도 application을
//   물리 삭제하지 않는다(삭제·탈퇴 모두 status 업데이트). 따라서 application 존재
//   검사가 두 관계를 전이적으로 포함한다. workDate만으로 질의하면 같은 날짜의
//   **다른 공고** 기록까지 걸리므로 그 방향은 쓰지 않는다.
//
// employment_contracts 는 toId를 직접 가지므로 별도로 확인한다 — application이
// 외부 요인으로 유실된 legacy 상태에서도 계약 기록이 관계 성립을 증명한다.

// 관계 확인 결과. blocked면 삭제 불가, reason은 메시지 분기·로그용.
type RelationCheck = {blocked: boolean; reason: string};

/**
 * [POSTING-V2-01C.1] TO 전체에 연결된 관계가 하나라도 있는지 확인한다.
 * lifecycle status(DRAFT/SCHEDULED/ACTIVE/FULL/CLOSED/EXPIRED)와 무관하게 동일 적용.
 * 질의 실패는 관계 0으로 보지 않고 차단한다 — destructive라 fail-closed.
 * @param {string} toId 대상 공고 id
 * @param {string} businessId 교차검증된 사업장 id
 * @return {Promise<RelationCheck>} blocked=true면 삭제 불가
 */
async function assertNoPostingRelations(
  toId: string,
  businessId: string,
): Promise<RelationCheck> {
  try {
    const [appSnap, contractSnap] = await Promise.all([
      // status 필터 없음 — 문서 존재 자체가 관계다
      db.collection("applications")
        .where("toId", "==", toId)
        .where("businessId", "==", businessId)
        .limit(1)
        .get(),
      db.collection("employment_contracts")
        .where("toId", "==", toId)
        .limit(1)
        .get(),
    ]);
    if (!appSnap.empty) return {blocked: true, reason: "APPLICATION_EXISTS"};
    if (!contractSnap.empty) return {blocked: true, reason: "CONTRACT_EXISTS"};
    return {blocked: false, reason: ""};
  } catch (e) {
    console.error(`[deleteGuard] 관계 확인 실패 (toId=${toId}):`, e);
    // ERROR != ZERO 보다 강한 fail-closed: 확인 못 했으면 지우지 않는다
    return {blocked: true, reason: "RELATION_CHECK_FAILED"};
  }
}

/**
 * TO 삭제 차단 메시지 — 다음 행동(공고 종료)을 함께 안내한다.
 * @param {string} reason assertNoPostingRelations가 반환한 사유
 * @return {string} 사용자에게 보여줄 메시지
 */
function postingRelationBlockMessage(reason: string): string {
  if (reason === "RELATION_CHECK_FAILED") {
    return "지원·근무 기록을 확인하지 못해 삭제할 수 없습니다. 잠시 후 다시 시도해주세요.";
  }
  return "이 공고에는 지원·초대·근무 기록이 있어 삭제할 수 없습니다. " +
    "모집을 중단하려면 공고 종료를 이용해주세요.";
}

// ── [판정293 §10] 지원서별 쓰기 묶음을 쓰기 수 기준으로 끊어 커밋 ─────────────────────────────
//   묶음 = 지원서 1건과 그 지원서에 딸린 쓰기(grant 회수 등). 묶음은 **한 커밋 안에만** 들어간다(쪼개지 않는다).
//   커밋당 쓰기 ≤ SRV_APP_GROUP_MAX_WRITES(450 · Firestore 500 한도 아래 여유). 묶음 하나가 그보다 크면 **쓰기 전에** 거절한다
//   (지원서 1건의 grant 묶음을 임의로 나누지 않는다 — 판정293 §10 정책: 그런 지원서는 사람이 정리 · 코드 WRITE_GROUP_TOO_LARGE).
//   freshCheck 가 있으면 각 커밋 거래에서 그 커밋의 지원서를 다시 읽고(권한 판정 뒤 · 쓰기 전), 조건을 통과한 묶음만 쓴다 —
//   조회 스냅샷 뒤 다른 경로가 상태를 바꾼 지원서를 덮지 않는다. extra 는 그 커밋에서 **실제로 쓴** 지원서로 계산하는
//   추가 쓰기(카운터 등)이며 extraBudget 만큼 자리를 남겨 둔다. 거래 재시도 때 목록은 처음부터 다시 만든다.
const SRV_APP_GROUP_MAX_WRITES = 450;

// ── [판정294 F294-DEL-01] 공고·슬롯 삭제의 지원서 정리 — 지원서 1건 = 거래 1 ─────────────────────────────
//   지금 상태로 (취소 | 실근무 보존 | 이미 비활성) 을 정하고, 그 지원서의 열람권(auto · 개인 approved) 회수와
//   미서명 계약(pending_employer/pending_worker) 무효를 **같은 거래**에서 한다(예전: 확정 취소를 먼저 커밋하고
//   열람권은 다른 커밋 · 실패하면 취소된 지원서의 열람권이 approved 로 남고 재실행은 비활성이라 건너뛰었다).
//   거래 밖에서 모은 read-set(개인 열람권 · 계약 · 실근무 근태 ref)은 지원서 상태·활성 세대·공고/슬롯/사업장이
//   그때와 같을 때만 쓴다 — 다르면 다시 모아 다시 한다(최대 3회 · 그래도 바뀌면 미완료로 알린다).
//   이미 비활성인 지원서(앞 실행에서 취소됐거나 다른 경로로 끝남)도 남은 approved 열람권·미서명 계약을 정리한다 — 재실행이 수렴한다.
//   과대 묶음(지원서 1 + 열람권 + 계약 > 450)은 대상 전체를 모은 뒤 **어떤 쓰기보다 먼저** 거절한다.
//   권한은 거래마다 다시 판정한다(authorizeBusinessInTx · canManageTo). 읽기 쪽 fence(srvIdCardGrantApplicationLive)가 회수 전 틈을 막는다.
const SRV_POSTING_ACTIVE_STATUSES = ["PENDING", "CONFIRMED", "CONTRACT_PENDING"];
const SRV_POSTING_CLEANUP_ATTEMPTS = 3;
type SrvPostingCleanupOpts = {
  toId: string;
  businessId: string;
  slotIds?: Set<string>;
  cancel: Record<string, unknown>;
  revokeReason: string;
  voidReason: string;
  stamp: unknown;
  preserveActualWork: boolean;
  // [판정296 정책 P5] 실제로 취소/거절한 지원서마다 근로자 알림을 **같은 거래의 영속 작업**으로(커밋 뒤 fire-and-forget 0).
  //   작업 id = {event}_{appId}_g{활성 세대} — appId 단독 id 아님 · 재활성 세대/사건에 결속 · 재시도 멱등.
  notify?: {event: string; payload: (fd: FirebaseFirestore.DocumentData, appId: string, priorStatus: string) =>
    Record<string, unknown> | null};
};
type SrvPostingCleanupPlan = {
  ref: FirebaseFirestore.DocumentReference;
  exists: boolean;
  status: string;
  gen: number;
  key: string;
  grantRefs: FirebaseFirestore.DocumentReference[];
  contractRefs: FirebaseFirestore.DocumentReference[];
  workRefs: FirebaseFirestore.DocumentReference[];
};
type SrvPostingCleanupOutcome = {
  id: string;
  outcome: "canceled" | "preserved" | "inactiveCleaned" | "inactive" | "skipped" | "changed" | "failed";
  priorStatus?: string;
  data?: FirebaseFirestore.DocumentData;
  grantsRevoked: number;
  contractsVoided: number;
  reason?: string;
};

function srvPostingScopeKey(d: FirebaseFirestore.DocumentData): string {
  return `${d.toId ?? ""}|${d.slotId ?? ""}|${d.businessId ?? ""}`;
}

async function srvPostingCleanupPlanOf(
  ref: FirebaseFirestore.DocumentReference, opts: SrvPostingCleanupOpts
): Promise<SrvPostingCleanupPlan> {
  const snap = await ref.get();
  const empty = {ref, exists: false, status: "", gen: 0, key: "", grantRefs: [], contractRefs: [], workRefs: []};
  if (!snap.exists) return empty;
  const d = snap.data()!;
  const status = (d.status as string | undefined) ?? "";
  const grantRefs: FirebaseFirestore.DocumentReference[] = [db.collection("idCardAccessRequests").doc(`auto_${ref.id}`)];
  const uid = d.uid as string | undefined;
  if (typeof uid === "string" && uid.length > 0) {
    const pSnap = await db.collection("idCardAccessRequests")
      .where("applicationId", "==", ref.id)
      .where("targetUserId", "==", uid)
      .where("status", "==", "approved")
      .get();
    for (const pd of pSnap.docs) if (pd.id !== `auto_${ref.id}`) grantRefs.push(pd.ref);
  }
  const cSnap = await db.collection("employment_contracts")
    .where("applicationId", "==", ref.id)
    .where("status", "in", ["pending_employer", "pending_worker"])
    .get();
  const workRefs = opts.preserveActualWork && CONFIRMED_STATUSES.includes(status) ?
    await srvActualWorkAttendanceRefs(ref.id, d) : [];
  return {ref, exists: true, status, gen: srvActivationGeneration(d), key: srvPostingScopeKey(d),
    grantRefs, contractRefs: cSnap.docs.map((c) => c.ref), workRefs};
}

function srvPostingCleanupSize(plan: SrvPostingCleanupPlan): number {
  return 1 + plan.grantRefs.length + plan.contractRefs.length;
}

function srvPostingCleanupTooLarge(plan: SrvPostingCleanupPlan): HttpsError {
  return new HttpsError("failed-precondition",
    "한 지원서에 정리할 기록이 너무 많아 처리할 수 없습니다. 관리자에게 문의해 주세요.",
    {code: "WRITE_GROUP_TOO_LARGE", applicationId: plan.ref.id, writes: srvPostingCleanupSize(plan),
      budget: SRV_APP_GROUP_MAX_WRITES});
}

async function srvPostingCleanupCommit(
  callerUid: string, plan: SrvPostingCleanupPlan, opts: SrvPostingCleanupOpts
): Promise<SrvPostingCleanupOutcome | "retry"> {
  return db.runTransaction(async (tx) => {
    await authorizeBusinessInTx(tx, callerUid, opts.businessId, {perm: "canManageTo"});
    const fresh = await tx.get(plan.ref);
    const base = {id: plan.ref.id, grantsRevoked: 0, contractsVoided: 0};
    if (!fresh.exists) return {...base, outcome: "skipped" as const, reason: "NOT_FOUND"};
    const fd = fresh.data()!;
    const st = (fd.status as string | undefined) ?? "";
    // 모았을 때와 지금이 다르면(상태 · 활성 세대 · 공고/슬롯/사업장) 모은 read-set 을 쓰지 않는다 — 다시 모은다.
    if (!plan.exists || st !== plan.status || srvActivationGeneration(fd) !== plan.gen ||
        srvPostingScopeKey(fd) !== plan.key) return "retry";
    if (fd.toId !== opts.toId || fd.businessId !== opts.businessId ||
        (opts.slotIds && !opts.slotIds.has(fd.slotId as string))) {
      return {...base, outcome: "skipped" as const, reason: "OUT_OF_SCOPE"};
    }
    const grantSnaps = plan.grantRefs.length > 0 ? await tx.getAll(...plan.grantRefs) : [];
    const contractSnaps = plan.contractRefs.length > 0 ? await tx.getAll(...plan.contractRefs) : [];
    const workSnaps = plan.workRefs.length > 0 ? await tx.getAll(...plan.workRefs) : [];
    const active = SRV_POSTING_ACTIVE_STATUSES.includes(st);
    if (active && CONFIRMED_STATUSES.includes(st) && opts.preserveActualWork &&
        workSnaps.some((w) => w.exists && srvActualWorkReasonOf(w.data()) != null)) {
      // 실근무가 있으면 지원서·열람권·계약 모두 그대로 둔다(근무 사실 · 급여 처리 근거).
      return {...base, outcome: "preserved" as const, data: fd};
    }
    // [P5] 알림 작업 — 읽기는 쓰기 전에(같은 사건·세대 작업이 이미 있으면 다시 만들지 않는다)
    const notifPayload = active && opts.notify ? opts.notify.payload(fd, plan.ref.id, st) : null;
    const notifJobRef = notifPayload ?
      db.collection(NOTIF_JOB_COL).doc(`${opts.notify!.event}_${plan.ref.id}_g${srvActivationGeneration(fd)}`) : null;
    const notifJobSnap = notifJobRef ? await tx.get(notifJobRef) : null;
    if (active) tx.update(plan.ref, opts.cancel);
    if (notifJobRef && notifPayload && notifJobSnap && !notifJobSnap.exists && typeof fd.uid === "string") {
      tx.create(notifJobRef, srvNotificationJobDoc("direct", {
        sourceKind: opts.notify!.event,
        sourceId: plan.ref.id,
        recipientUid: fd.uid,
        notificationId: notifJobRef.id,
        payload: notifPayload,
      }));
    }
    let g = 0;
    for (const gs of grantSnaps) {
      if (gs.exists && gs.get("status") === "approved") {
        tx.update(gs.ref, {status: "revoked", revokedAt: opts.stamp, revokeReason: opts.revokeReason});
        g++;
      }
    }
    let c = 0;
    for (const cs of contractSnaps) {
      if (cs.exists && ["pending_employer", "pending_worker"].includes((cs.get("status") as string) ?? "")) {
        tx.update(cs.ref, {status: "voided", voidedAt: opts.stamp, voidReason: opts.voidReason});
        c++;
      }
    }
    return {...base, outcome: active ? "canceled" as const : (g + c > 0 ? "inactiveCleaned" as const : "inactive" as const),
      priorStatus: active ? st : undefined, data: fd, grantsRevoked: g, contractsVoided: c};
  });
}

/**
 * 대상 지원서 전체를 정리한다. 1) 전부 계획(읽기만) → 과대 묶음 사전 거절(쓰기 0) 2) 지원서별 거래(동시 10 · 바뀌면 재계획)
 * 3) 권한 거절은 반영 범위와 함께(PERMISSION_REVOKED_MIDWAY) · 그 밖의 실패·끝내 바뀐 건은 CLEANUP_INCOMPLETE 로 알린다(성공 응답 0).
 */
async function srvPostingCleanupAll(
  callerUid: string, refs: FirebaseFirestore.DocumentReference[], opts: SrvPostingCleanupOpts,
  done: Record<string, number>, doneKeys: {canceled: string; contracts?: string}
): Promise<SrvPostingCleanupOutcome[]> {
  const CONC = 10;
  const plans: SrvPostingCleanupPlan[] = [];
  for (let i = 0; i < refs.length; i += CONC) {
    plans.push(...await Promise.all(refs.slice(i, i + CONC).map((r) => srvPostingCleanupPlanOf(r, opts))));
  }
  for (const pl of plans) {
    if (srvPostingCleanupSize(pl) > SRV_APP_GROUP_MAX_WRITES) throw srvPostingCleanupTooLarge(pl);
  }
  const outcomes: SrvPostingCleanupOutcome[] = [];
  let denied: unknown = null;
  for (let i = 0; i < plans.length; i += CONC) {
    const rs = await Promise.allSettled(plans.slice(i, i + CONC).map(async (p0) => {
      let pl = p0;
      for (let a = 0; a < SRV_POSTING_CLEANUP_ATTEMPTS; a++) {
        if (a > 0) {
          pl = await srvPostingCleanupPlanOf(pl.ref, opts);
          if (srvPostingCleanupSize(pl) > SRV_APP_GROUP_MAX_WRITES) throw srvPostingCleanupTooLarge(pl);
        }
        const r = await srvPostingCleanupCommit(callerUid, pl, opts);
        if (r !== "retry") return r;
      }
      return {id: pl.ref.id, outcome: "changed" as const, grantsRevoked: 0, contractsVoided: 0, reason: "STATE_CHANGED"};
    }));
    rs.forEach((r, k) => {
      const id = plans[i + k].ref.id;
      if (r.status === "fulfilled") {
        outcomes.push(r.value);
        if (r.value.outcome === "canceled") done[doneKeys.canceled] = (done[doneKeys.canceled] ?? 0) + 1;
        if (doneKeys.contracts) done[doneKeys.contracts] = (done[doneKeys.contracts] ?? 0) + r.value.contractsVoided;
      } else {
        const e = r.reason;
        if (e instanceof HttpsError && e.code === "permission-denied") denied = e;
        const code = e instanceof HttpsError ? ((e.details as {code?: string} | undefined)?.code ?? e.code) : "ERROR";
        console.error(`[postingCleanup] ${id} 정리 실패(${code}):`, e);
        outcomes.push({id, outcome: "failed", grantsRevoked: 0, contractsVoided: 0, reason: code});
      }
    });
    if (denied) srvRethrowPartialDenied(denied, done);
  }
  const bad = outcomes.filter((o) => o.outcome === "changed" || o.outcome === "failed");
  if (bad.length > 0) {
    throw new HttpsError("aborted", "일부 지원서 정리를 마치지 못했습니다. 잠시 뒤 다시 시도해 주세요.",
      {code: "CLEANUP_INCOMPLETE", ...done, unresolvedCount: bad.length,
        unresolved: bad.slice(0, 50).map((o) => ({id: o.id, reason: o.reason}))});
  }
  return outcomes;
}

// ── [POSTING-AUTH-44] 앞 단계가 커밋된 뒤 권한이 막히면 반영 범위를 알리고 거절한다(거짓 성공 없음) ──
function srvRethrowPartialDenied(e: unknown, done: Record<string, number>): never {
  if (e instanceof HttpsError && e.code === "permission-denied" && Object.values(done).some((n) => n > 0)) {
    throw new HttpsError("permission-denied", "TO 관리 권한이 없습니다.",
      {code: "PERMISSION_REVOKED_MIDWAY", ...done});
  }
  throw e;
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  PENDING_STATUSES,
  ARCHIVE_REOPEN_MESSAGE,
  syncGroupMasterStatus,
  isEffectiveActiveTOForQuota,
  buildPostingCapacityScopeKey,
  resolvePostingCapacityContextTx,
  getEffectiveActivePostingCountTx,
  srvNormalizeTimestampField,
  srvNormalizeWorkDetailTimestamps,
  srvAssertUniqueWorkDetailIds,
  srvAssertWorkDetailTimesStrict,
  _ToMatchSlot,
  _dispatchToMatchNotifications,
  generateWdId,
  srvAssertValidRequiredCount,
  srvSyncToStatusSafely,
  srvFlexToFullFromSlots,
  srvTsAtLeast,
  srvThrowMinWage52,
  srvSlotEntries52,
  SrvWorkTypeCatalog,
  srvWorkTypeCatalog,
  assertWorkTypesInBusiness,
  srvBindWorkTypeIds,
  RelationCheck,
  assertNoPostingRelations,
  postingRelationBlockMessage,
  SRV_APP_GROUP_MAX_WRITES,
  srvPostingCleanupAll,
  srvRethrowPartialDenied,
};
