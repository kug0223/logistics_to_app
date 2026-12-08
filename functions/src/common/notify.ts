// common/notify.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {Timestamp} from "firebase-admin/firestore";
import * as admin from "firebase-admin";
import {
  activationGeneration as agActivationGeneration,
  scheduleConflictNotificationId as agScheduleConflictNotificationId,
} from "../activation_generation";
import {srvDeletionBarrierExistsInTx} from "./callable";
import {db} from "./firebase";

// ─── 리뷰 요청 알림 헬퍼 ────────────────────────────────────────
/**
 * 리뷰 작성 요청 알림 전송
 * @param {string} targetId - admin role: businessId, worker role: 근무자 uid
 * @param {string} counterpartName - 상대방 이름
 * @param {string} requestKey - 리뷰 요청 문서 ID
 * @param {number} year - 리뷰 연도
 * @param {number} month - 리뷰 월
 * @param {"admin" | "worker"} role - 수신자 역할
 * @param {string} businessId - CF 발신자-수신자 검증 및 딥링크 라우팅용
 */
async function _sendReviewRequestNotification(
  targetId: string,
  counterpartName: string,
  requestKey: string,
  year: number,
  month: number,
  role: "admin" | "worker",
  businessId: string
): Promise<void> {
  try {
    const title = "리뷰 작성 요청";
    const body =
      role === "admin" ?
        `${counterpartName}님에 대한 ${year}년 ${month}월 리뷰를 작성해 주세요.` :
        `${counterpartName}에 대한 ${year}년 ${month}월 리뷰를 작성해 주세요.`;

    // admin role: targetId = businessId → adminIds 배열 전체에 발송 (ownerId fallback)
    if (role === "admin") {
      const bizDoc = await db.collection("businesses").doc(targetId).get();
      const bizData = bizDoc.data();
      let adminIds: string[] = Array.isArray(bizData?.adminIds) ? (bizData!.adminIds as string[]) : [];
      if (adminIds.length === 0 && bizData?.ownerId) {
        adminIds = [bizData.ownerId as string];
      }
      if (adminIds.length === 0) {
        console.log(`  ⚠️ 리뷰 알림 스킵 — adminIds 없음 (bizId=${targetId})`);
        return;
      }
      await Promise.all(adminIds.map((adminUid) =>
        srvPersistNotification(adminUid, {
          userId: adminUid,
          type: "reviewRequest", // 구버전 "REVIEW_REQUEST" → camelCase 통일 (Dart enum과 동기화)
          category: "admin", // [Phase 2] 관리자에게 발송 → admin
          title,
          body,
          data: {requestKey, action: "writeReview", businessId},
          isRead: false,
          createdAt: Timestamp.now(),
        })
      ));
      return;
    }

    // worker role: targetId = workerUid
    const userId = targetId;
    await srvPersistNotification(userId, {
      userId,
      type: "reviewRequest", // 구버전 "REVIEW_REQUEST" → camelCase 통일 (Dart enum과 동기화)
      category: "personal", // [Phase 2] 근무자에게 발송 → personal
      title,
      body,
      data: {requestKey, action: "writeReview", businessId},
      isRead: false,
      createdAt: Timestamp.now(),
    });
  } catch (e) {
    console.log(`  ⚠️ 리뷰 알림 실패 (${targetId}):`, e);
  }
}
// ─── [L56 · I7 · 판정291 B5] 알림 영속 작업(outbox) ─────────────────────────────────
//
//   도메인 거래와 **같은 거래**에서 작업 문서를 남기고, 실제 알림 fan-out 은 작업 trigger(재시도 선언)와
//   sweeper 가 한다. 함수 반환 뒤 async 만 믿는 방식은 쓰지 않는다(반환 뒤 CPU 진행이 보장되지 않는다).
//   · 작업 id 는 결정적이다(toMatch__{toId} · direct__{kind}__{domainId}) — 같은 사건의 작업은 하나.
//   · 알림 문서 id 도 결정적 create(기존 helper) — 작업이 몇 번 다시 돌아도 수신자당 알림 1개.
//   · 점유(lease)로 동시 실행을 한 곳으로 모은다(trigger 중복 전달·sweeper 겹침). FCM 정확히 1회는 주장하지 않는다.
//   · 상태: pending → running → done | (실패) pending(재시도) … attempts 5 → failed(관측 · throw 0).
//   클라이언트 rules 규칙 없음 = 기본 거부(서버 전용 컬렉션). 응답 성공 = 도메인 커밋 + 작업 접수(푸시 전달 아님).
const NOTIF_JOB_COL = "notification_jobs";

/** 작업 문서 기본 모양 — 거래 안에서 create 한다. */
function srvNotificationJobDoc(kind: string, fields: Record<string, unknown>): Record<string, unknown> {
  return {
    kind, ...fields,
    status: "pending", attempts: 0, leaseUntil: null, lastError: null,
    progress: null, schemaVersion: 1,
    createdAt: admin.firestore.FieldValue.serverTimestamp(),
    startedAt: null, finishedAt: null,
  };
}

/**
 * [R7-P4.4E.11C.0C.0a.5 §28] persistent notification 생성 결과.
 *
 *   `suppressed` 는 오류가 아니다 — 수신자가 계정 삭제 파괴 단계에 들어갔다는
 *   뜻이고, 그 경우 알림을 만들지 않는 것이 정상 결과다(§21).
 */
type SrvNotificationPersistResult = {
  /** Firestore 문서를 만들었는가. */
  created: boolean;
  /** 수신자 barrier 때문에 생략했는가. */
  suppressed: boolean;
  /** 만든 문서 id (생략됐으면 null). */
  notificationId: string | null;
};

/**
 * [R7-P4.4E.11C.0C.0a.5 §0·§12·§17·§18] **persistent notification 의 canonical
 * authority.**
 *
 *   이 프로젝트의 알림은 약 70곳에서 직접 `users/{uid}/notifications` 에
 *   쓰고 있었다. 그래서 수신자가 탈퇴한 뒤에도 — 보존된 근태에서 늦게 오는
 *   급여 사건처럼 — 새 알림이 생길 수 있었고, 그때는 지울 주인이 없다.
 *   `accountStatus` 는 user 문서와 함께 사라지므로 쓸 수 없다(§3·§4).
 *   **살아남는 tombstone 이 유일한 canonical source 다**(§2).
 *
 *   emitter 70곳에 `if (user exists)` 를 심는 대신 persistence 자체를 한 곳이
 *   소유한다. barrier read 와 create 가 **같은 transaction** 에 있으므로
 *   freeze 가 그 사이에 commit 되면 ABORTED → 재시도 → barrier 확인 →
 *   생성 0 이다(§19). transaction 밖 precheck 는 그 창을 닫지 못한다(§18).
 *
 *   [§20] barrier 읽기가 실패하면 쓰지 않는다 — UNKNOWN 을 "수신 가능"으로
 *   바꾸지 않는다. helper 가 throw 하므로 호출부의 기존 오류 처리로 흐른다.
 *
 *   [§13] domain 권한·알림 정책·deep link·fanout 권한은 이 helper 의 책임이
 *   아니다. 그것은 emitter 가 이미 판단하고 있고 그대로 둔다.
 *
 * @param {string} recipientUid 수신자
 * @param {Record<string, unknown>} payload 알림 문서 내용 (그대로 저장)
 * @return {Promise<SrvNotificationPersistResult>} 생성 결과
 */
async function srvPersistNotification(
  recipientUid: string,
  payload: Record<string, unknown>
): Promise<SrvNotificationPersistResult> {
  return srvPersistNotificationWithId(recipientUid, null, payload);
}

/**
 * [R7-P4.4E.11C.0C.0a.5 §15·§16] 결정적 id 버전.
 *
 *   기존 writer 중 상당수는 `doc(`type_${domainId}`).create(...)` 로 **중복
 *   발송을 막고** 있었다. 그 의미를 바꾸지 않는다 — `create` 는 문서가 이미
 *   있으면 ALREADY_EXISTS(code 6)로 실패하고, 호출부의 기존 catch 가 그것을
 *   중복으로 읽는다. random id 로 바꾸지 않는다(§15).
 *
 * @param {string} recipientUid 수신자
 * @param {string | null} notificationId 결정적 id (null 이면 random)
 * @param {Record<string, unknown>} payload 알림 문서 내용
 * @return {Promise<SrvNotificationPersistResult>} 생성 결과
 */
/**
 * [12-06 감사6 N-05] 알림 문서 공통 기본값 — 쓰는 쪽이 빠뜨려도 읽음·받는 사람 필드를 채운다.
 * 앱의 '모두 읽음'은 `isRead == false` 질의로 찾는다 — 필드가 없는 문서(재확인 계열 3곳)는 걸리지 않아
 * 영원히 미읽음으로 남았다. 쓰는 쪽이 준 값이 이긴다.
 * @param {string} recipientUid 받는 사람
 * @param {Record<string, unknown>} payload 알림 본문
 * @return {Record<string, unknown>} 기본값을 채운 본문
 */
function srvNotificationWithDefaults(
  recipientUid: string,
  payload: Record<string, unknown>
): Record<string, unknown> {
  return {isRead: false, userId: recipientUid, ...payload};
}

async function srvPersistNotificationWithId(
  recipientUid: string,
  notificationId: string | null,
  payload: Record<string, unknown>
): Promise<SrvNotificationPersistResult> {
  if (typeof recipientUid !== "string" || recipientUid.length === 0 ||
      recipientUid.includes("/") || recipientUid.includes("..")) {
    // 수신자를 특정할 수 없으면 쓰지 않는다 — barrier 판정도 불가능하다.
    return {created: false, suppressed: true, notificationId: null};
  }
  payload = srvNotificationWithDefaults(recipientUid, payload); // [12-06 감사6 N-05]
  const col = db.collection("users").doc(recipientUid)
    .collection("notifications");
  const ref = notificationId ? col.doc(notificationId) : col.doc();
  const created = await db.runTransaction(async (tx) => {
    if (await srvDeletionBarrierExistsInTx(tx, recipientUid)) return false;
    tx.create(ref, payload);
    return true;
  });
  return {
    created,
    suppressed: !created,
    notificationId: created ? ref.id : null,
  };
}

/**
 * [R7-APPLICATION-LIFECYCLE.1E.1] 관계 문서의 **활성화 세대**.
 *
 *   Application 문서 identity 와 Application 사건 identity 는 다르다.
 *   canonical Apply writer 는 inactive 관계(CANCELED·AUTO_CANCELED·REJECTED)를
 *   **같은 결정적 docId 에서** 되살린다. 그래서 한 문서가
 *
 *     PENDING → 자동취소(겹침) → 재지원 → PENDING → 자동취소(겹침)
 *
 *   를 겪을 수 있고, 두 자동취소는 서로 다른 사건이다. docId 만으로 알림
 *   identity 를 만들면 두 사건이 한 문서를 공유해 두 번째가 첫 번째를
 *   덮어쓴다 — 그리고 FCM dispatcher 는 `onDocumentCreated` 이므로 덮어쓰기로는
 *   **재발송되지 않는다**. 즉 두 번째 실제 취소가 조용히 사라진다.
 *
 *   세대는 "이 관계가 몇 번째로 활성화됐는가"다. 필드가 없는 legacy 문서는
 *   0 으로 읽는다 — backfill 을 요구하지 않는다.
 *
 * @param {FirebaseFirestore.DocumentData | undefined} d 관계 문서 데이터
 * @return {number} 활성화 세대 (없으면 0)
 */
function srvActivationGeneration(
  d: FirebaseFirestore.DocumentData | undefined
): number {
  return agActivationGeneration(d as {activationGeneration?: unknown});
}

/**
 * [R7-APPLICATION-LIFECYCLE.1E.1] 일정 겹침 자동취소 알림의 **사건 id**.
 *
 *   문서 identity 하나로는 부족하다(위 설명). 세대를 붙여 사건마다 다른
 *   문서가 되게 하고, 같은 사건의 재시도는 같은 문서로 수렴하게 한다.
 *   id 구성의 주인은 이 함수 하나다 — writer 별로 문자열을 짓지 않는다.
 *
 * @param {string} applicationId 접힌 관계 문서 id
 * @param {number} generation 그 관계의 활성화 세대
 * @return {string} 결정적 알림 문서 id
 */
function srvScheduleConflictNotificationId(
  applicationId: string, generation: number
): string {
  return agScheduleConflictNotificationId(applicationId, generation);
}

/**
 * [R7-APPLICATION-LIFECYCLE.1E §14·§16] **호출자의 transaction 안에서** 쓰는
 * canonical writer.
 *
 *   `srvPersistNotificationWithId` 는 자기 transaction 을 연다. 그래서 이미
 *   transaction 안에 있는 writer — 좌석 계약의 쓰기 단계처럼 — 는 그것을 쓸 수
 *   없다. 그렇다고 그 자리에서 알림 subcollection 을 직접 쓰면 알림 writer 가
 *   다시 흩어진다. 그래서 같은 의미를 동기 버전으로 둔다.
 *
 *   **barrier 는 호출자의 책임이다.** transaction 은 쓰기 뒤의 읽기를 허용하지
 *   않으므로 여기서 tombstone 을 읽을 수 없다. 호출자는 **읽기 구간에서**
 *   `srvDeletionBarrierExistsInTx` 로 수신자를 확인하고, barrier 가 서 있으면
 *   이 함수를 부르지 않는다(좌석 계약은 `plan.notifySuppressed`).
 *
 *   `set` 이다. `create` 는 같은 문서가 있으면 던지므로 — 비동기 버전은 그
 *   throw 를 중복 발송 차단으로 쓰지만 — 여기서는 호출자의 transaction 전체를
 *   실패시킨다. 즉 선의의 재시도가 **도메인 커밋 자체**를 깨뜨린다. id 가
 *   결정적이면 `set` 으로도 문서는 하나이므로 중복 차단은 그대로다.
 *
 * @param {FirebaseFirestore.Transaction} tx 진행 중인 transaction
 * @param {string} recipientUid 수신자
 * @param {string} notificationId 결정적 id (중복 차단의 근거)
 * @param {Record<string, unknown>} payload 알림 문서 내용 (그대로 저장)
 * @return {boolean} 썼는가
 */
function srvPersistNotificationInTx(
  tx: FirebaseFirestore.Transaction,
  recipientUid: string,
  notificationId: string,
  payload: Record<string, unknown>
): boolean {
  if (typeof recipientUid !== "string" || recipientUid.length === 0 ||
      recipientUid.includes("/") || recipientUid.includes("..")) {
    // 수신자를 특정할 수 없으면 쓰지 않는다 — 비동기 버전과 같은 판단이다.
    return false;
  }
  if (typeof notificationId !== "string" || notificationId.length === 0 ||
      notificationId.includes("/") || notificationId.includes("..")) {
    return false;
  }
  payload = srvNotificationWithDefaults(recipientUid, payload); // [12-06 감사6 N-05]
  tx.set(
    db.collection("users").doc(recipientUid)
      .collection("notifications").doc(notificationId),
    payload);
  return true;
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  srvNotificationWithDefaults,
  _sendReviewRequestNotification,
  NOTIF_JOB_COL,
  srvNotificationJobDoc,
  srvPersistNotification,
  srvPersistNotificationWithId,
  srvActivationGeneration,
  srvScheduleConflictNotificationId,
  srvPersistNotificationInTx,
};
