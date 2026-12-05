// common/errors.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError} from "firebase-functions/v2/https";
import {Timestamp} from "firebase-admin/firestore";
import * as admin from "firebase-admin";
import {db} from "./firebase";

/**
 * 한 Application의 실근무 개시 여부를 판정할 때 읽어야 할 attendance ref 목록.
 *
 * attendance docId는 `{applicationId}_{yyyyMMdd}`로 결정적이다. 그래서
 * 쿼리 결과(이미 있는 row)에 더해 "근무일"과 "오늘"의 결정적 id를 함께
 * 돌려준다 — pre-query 이후 새로 생긴 체크인을 transaction이 읽을 수 있어야
 * cancel ‖ check-in race에서 승자가 정해진다(쿼리는 TX 안에서 쓸 수 없다).
 *
 * @param {string} applicationId 지원서 문서 ID
 * @param {admin.firestore.DocumentData} appData 지원서 데이터
 * @return {Promise<FirebaseFirestore.DocumentReference[]>} 읽어야 할 ref들
 */
/**
 * [server_297 · H3 같은 꼴] 정렬 없는 limit 한 페이지를 '전부'처럼 쓰지 않는다 — 문서 id 순(startAfter)으로 끝까지 읽는다.
 *   max 를 넘으면 truncated=true(호출자가 모름 = 막음/보수 쪽으로 처리). get 은 db 질의 또는 거래(tx.get).
 *   q 에는 limit 을 붙이지 않고 넘긴다.
 */
async function srvQueryAllDocs(
  q: FirebaseFirestore.Query, page: number, max: number,
  get: (qq: FirebaseFirestore.Query) => Promise<FirebaseFirestore.QuerySnapshot> = (qq) => qq.get(),
): Promise<{docs: FirebaseFirestore.QueryDocumentSnapshot[]; truncated: boolean}> {
  const docs: FirebaseFirestore.QueryDocumentSnapshot[] = [];
  let last: FirebaseFirestore.QueryDocumentSnapshot | undefined;
  for (;;) {
    const s = await get((last ? q.startAfter(last) : q).limit(page));
    docs.push(...s.docs);
    if (s.docs.length < page) return {docs, truncated: false};
    if (docs.length >= max) return {docs, truncated: true};
    last = s.docs[s.docs.length - 1];
  }
}

// [N2 · D296-FCM-01] trigger 문서의 실제 ref — 이벤트 본문(protobuf Document.name)에서 만든 snapshot 의 ref 를 쓴다.
//   event.params 는 CloudEvent `document` 속성(HTTP 헤더)을 자른 값이라 문서 id 에 한글·공백 등 비 ASCII 가 있으면
//   원래 id 와 달라진다(장기 지원 docId `{toId}_{업무}_{시작}_{끝}_{uid}` · 그 근태 `{appId}_{날짜}` · 그 id 를 품은 알림 id).
//   firebase-functions 7.3.2 는 값이 없는 쪽 snapshot(삭제 이벤트의 after · 생성 이벤트의 before)을 같은 헤더 경로로 만든다 —
//   그래서 **exists 인 snapshot 만** 믿는다(삭제는 before.ref). 둘 다 없으면 params 경로로 대신하고 경고한다.
//   params id 와 다르면 진단 경고만 남긴다(id 원문·개인정보 로그 0).
function srvEventDocRef(
  snaps: Array<{exists?: boolean; ref?: FirebaseFirestore.DocumentReference} | undefined | null>,
  fallbackPath: string, label: string, paramsId: unknown
): FirebaseFirestore.DocumentReference {
  let ref: FirebaseFirestore.DocumentReference | null = null;
  for (const s of snaps) {
    if (s && s.exists === true && s.ref) {
      ref = s.ref;
      break;
    }
  }
  if (!ref) {
    console.warn(`[${label}] 이벤트 본문에 문서 값이 없다 — params 경로로 대신한다`);
    ref = db.doc(fallbackPath);
  }
  if (typeof paramsId === "string" && paramsId !== ref.id) {
    console.warn(`[${label}] event.params 의 문서 id 가 본문 ref 와 다르다(비 ASCII id 추정) — 본문 ref 를 쓴다`);
  }
  return ref;
}

/**
 * 닫힌 옛 표면의 공통 거절. 목록·처분은 server_impl_1.md 의 writer 처분표.
 * @param {string} reason LEGACY_SIGNUP_CLOSED | LEGACY_PASS_FLOW_CLOSED
 * @return {HttpsError} 던질 오류
 */
function srvLegacyClosed(reason: string): HttpsError {
  return new HttpsError("failed-precondition",
    `${reason} 이 가입·인증 방식은 더 이상 지원하지 않습니다. 카카오로 시작해 주세요.`,
    {reason});
}

// ─── Firestore 직렬화 헬퍼 ───────────────────────────────────────────────────
// CF onCall 응답 시 Firestore Timestamp는 자동으로 {_seconds, _nanoseconds} Map으로
// JSON 직렬화됨. 중첩 Map/Array 내부도 재귀 처리한다.
function serializeFirestoreData(
  data: Record<string, unknown>
): Record<string, unknown> {
  const result: Record<string, unknown> = {};
  for (const [key, value] of Object.entries(data)) {
    if (value instanceof Timestamp) {
      result[key] = {_seconds: value.seconds, _nanoseconds: value.nanoseconds};
    } else if (Array.isArray(value)) {
      result[key] = value.map((item) =>
        item instanceof Timestamp
          ? {_seconds: item.seconds, _nanoseconds: item.nanoseconds}
          : typeof item === "object" && item !== null
          ? serializeFirestoreData(item as Record<string, unknown>)
          : item
      );
    } else if (typeof value === "object" && value !== null) {
      result[key] = serializeFirestoreData(value as Record<string, unknown>);
    } else {
      result[key] = value;
    }
  }
  return result;
}

// ═══════════════════════════════════════════════════════════
// 📊 TO 통계 자동 동기화 트리거
// ═══════════════════════════════════════════════════════════

/**
 * applications 문서의 status가 변경될 때마다 TO 카운터를 실제 데이터 기준으로 재계산.
 * - 앱 코드의 +1/-1 증감이 실패해도 CF가 자동으로 정확한 값으로 수렴시킴
 * - statsBatch 분리 문제(S36) 원천 해결
 */
// [판정296 §2-6 C1 · P4] retry:true — 일시 실패(UNAVAILABLE 등)를 ACK 로 잃지 않는다. 재집계는 절대값 count 라 재실행이 멱등이다.
//   영구 오류(일시 오류 코드가 아닌 것)는 재시도로 낫지 않는다 — 대상·원인·재집계 경로를 stats_sync_failures 에 남기고 ACK 한다.
const SRV_TRANSIENT_GRPC = new Set([4, 8, 10, 13, 14, "deadline-exceeded", "resource-exhausted", "aborted", "internal", "unavailable",
  "DEADLINE_EXCEEDED", "RESOURCE_EXHAUSTED", "ABORTED", "INTERNAL", "UNAVAILABLE"]);
function srvIsTransientError(e: unknown): boolean {
  const c = (e as {code?: unknown})?.code;
  if (c !== undefined && SRV_TRANSIENT_GRPC.has(c as never)) return true;
  const m = String((e as Error)?.message ?? e);
  return /UNAVAILABLE|DEADLINE_EXCEEDED|ABORTED|RESOURCE_EXHAUSTED|ECONNRESET|ETIMEDOUT/.test(m);
}
// [server_299 · AUD-9 T2/T3/T4] retry:true trigger 의 오류 공통 처리 — syncTOStats 와 같은 꼴.
//   일시 오류는 재전파한다(retry:true 가 다시 실행). 그 밖의 오류는 재시도로 낫지 않으므로 trigger_failures 에
//   대상·원인·복구 경로를 남기고 ACK 한다(최대 7일 무한 재시도 0). 기록이 실패하면 원래 오류로 재시도에 넘긴다.
async function srvAckPermanentTriggerError(
  trigger: string, key: string, e: unknown, extra: Record<string, unknown>
): Promise<void> {
  if (srvIsTransientError(e)) throw e;
  console.error(`[${trigger}] 영구 오류 — 재시도하지 않고 기록 (key=${key}):`, e);
  await db.collection("trigger_failures").doc(`${trigger}__${key}`.replace(/\//g, "_")).set({
    trigger, key, ...extra,
    error: String((e as Error)?.message ?? e).slice(0, 500),
    at: admin.firestore.FieldValue.serverTimestamp(),
  }).catch((we) => { console.error(`[${trigger}] 영구 오류 기록 실패 — 재시도로 넘긴다:`, we); throw e; });
}

// ── [판정293 · impl_32 §5 · 같은 꼴 전수] 배열 id 입력 정규화 ─────────────────────────────────────
//   같은 id 가 한 호출에 두 번 오면 거래 안 같은 스냅샷을 두 번 보고 금액·카운터·감사가 이중 반영됐다
//   (MarkTransferredBatch · 중간정산 2종 · 노쇼 취소 좌석 복원 — 동적 재현).
//   형식이 틀린 id(문자열 아님 · 빈 값 · 1500자 초과 · '/' · '.' · '..')는 쓰기 전에 거절하고, 같은 id 는 **첫 위치만** 남긴다(입력 순서 유지).
//   상한 검사는 호출부가 받은 그대로 센다(기존 계약).
function srvNormalizeIdList(raw: unknown[], field: string): string[] {
  for (const id of raw) {
    if (typeof id !== "string" || id.length === 0 || id.length > 1500 ||
        id.includes("/") || id === "." || id === "..") {
      throw new HttpsError("invalid-argument", `${field} 형식이 올바르지 않습니다.`);
    }
  }
  return Array.from(new Set(raw as string[]));
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  srvQueryAllDocs,
  srvEventDocRef,
  srvLegacyClosed,
  serializeFirestoreData,
  srvIsTransientError,
  srvAckPermanentTriggerError,
  srvNormalizeIdList,
};
