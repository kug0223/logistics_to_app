// common/callable.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {
  onCall as fbOnCall,
  HttpsError,
  type CallableRequest,
  type CallableOptions,
} from "firebase-functions/v2/https";
import {db} from "./firebase";

// ═══════════════════════════════════════════════════════════
// [ALFIT-AUTH-KAKAO-ONBOARDING.1 · 판정281 B280-02 잔여] 탈퇴 중 계정의 **실제 권한 경계**.
//
//   탈퇴 freeze(account_deletion_tombstones/{uid}) 가 선 caller 는 블랙이든 아니든, 새 복구
//   토큰이든 freeze 전에 받아 둔 일반 토큰이든, **삭제 흐름 callable 만** 실행할 수 있다.
//   응답의 scope 표기나 token claim 이 아니라 호출마다 서버 상태(tombstone)를 읽어 판정한다.
//
//   이 파일의 모든 callable 은 아래 `onCall` 을 지난다(같은 이름 래퍼 — 원래 함수는 fbOnCall).
//   허용 목록은 `allowDuringAccountDeletion(opts)` 로 표시한 것뿐이다:
//     삭제 단계(PreData · Applications · Final) · 삭제 재개 상태 · 탈퇴 차단 미리보기 ·
//     탈퇴 KG 재확인(DeletionReauthStart · verifyPassAuth) · 본인 세션 무효화 ·
//     caller uid 를 쓰지 않는 bearer-secret 가입 세션 callable(새 가입은 별도 카카오 계정의 일).
//   인증 없는 호출(uid 없음)은 판정 대상이 아니다 — 그 callable 이 스스로 권한을 본다.
//   판정 읽기 실패는 통과로 바꾸지 않는다(fail-closed · unavailable).
//   다른 역할 UID(같은 사람의 생존 계정)는 tombstone 이 없으므로 영향 0.
// ═══════════════════════════════════════════════════════════
/**
 * 삭제 흐름 중에도 실행할 수 있는 callable 의 옵션 표시(열거되지 않는 표식 — 배포 옵션 불변).
 * @param {T} opts onCall 옵션 객체(이 callable 전용 객체여야 한다)
 * @return {T} 같은 객체
 */
function allowDuringAccountDeletion<T extends object>(opts: T): T {
  Object.defineProperty(opts, "__alfitAllowDuringAccountDeletion",
    {value: true, enumerable: false});
  return opts;
}

/**
 * 공통 진입 판정이 붙은 onCall.
 * @param {CallableOptions} opts 옵션
 * @param {Function} handler 원래 handler
 * @return {ReturnType<typeof fbOnCall>} callable
 */
// eslint-disable-next-line @typescript-eslint/no-explicit-any
function onCall(opts: CallableOptions, handler: (request: CallableRequest<any>) => any) {
  const allowed = (opts as unknown as Record<string, unknown>)[
    "__alfitAllowDuringAccountDeletion"] === true;
  if (allowed) return fbOnCall(opts, handler);
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  return fbOnCall(opts, async (request: CallableRequest<any>) => {
    await srvAssertCallerNotInDeletion(request.auth?.uid);
    return handler(request);
  });
}

/**
 * caller 가 탈퇴 freeze 중이면 거부한다.
 * @param {string | undefined} uid request.auth.uid
 * @return {Promise<void>} 거부면 throw
 */
async function srvAssertCallerNotInDeletion(uid: string | undefined): Promise<void> {
  if (!uid) return;
  let frozen: boolean;
  try {
    frozen = (await db.collection(ACCOUNT_DELETION_TOMBSTONE_COL).doc(uid).get()).exists;
  } catch (e) {
    console.error("[deletionFence] 상태 확인 실패 — fail closed");
    throw new HttpsError("unavailable", "잠시 후 다시 시도해 주세요.");
  }
  if (frozen) {
    throw new HttpsError("failed-precondition",
      "ACCOUNT_DELETION_IN_PROGRESS 탈퇴 처리 중인 계정은 탈퇴 마무리만 할 수 있습니다.",
      {reason: "ACCOUNT_DELETION_IN_PROGRESS"});
  }
}

/**
 * [R7-P4.4E.11C.0B §4·§6] 계정 삭제 write barrier 의 canonical collection.
 *
 *   `account_deletion_tombstones/{uid}` — 이 Firebase UID 가 계정 삭제의
 *   파괴 단계에 진입했고, 그 UID 소유 Storage 에 **새 bytes 를 더 이상
 *   허용하면 안 된다**는 뜻이다.
 *
 *   이것이 아닌 것: 사용자 profile · 탈퇴 이력 UI · 재가입 제한 record ·
 *   blacklist · Notification · Task. 그런 의미는 `deleted_accounts` 가
 *   따로 갖고 있고, 그 문서는 **무작위 auto-ID** 라서 Storage Rules 가
 *   `uid` 로 직접 조회할 수 없다(§3) — 그래서 별 lifecycle owner 를 둔다.
 */
const ACCOUNT_DELETION_TOMBSTONE_COL = "account_deletion_tombstones";

/**
 * [R7-P4.4E.11C.0C.0a §3·§6] live-user domain freeze projection 값.
 *
 *   canonical truth 는 tombstone 이다. 이 값은 user 문서가 **아직 살아 있는
 *   동안** domain writer 들이 추가 조회 없이 보는 projection 이다 — 이미
 *   `accountStatus !== "active"` 를 보는 writer 가 많아서, 새 gate 를
 *   여러 함수에 심는 대신 기존 gate 를 재사용한다.
 *
 *   이 값은 정지·제재·가입 미완료·승인 대기·휴면이 아니다.
 */
const ACCOUNT_STATUS_DELETING = "deleting";

/**
 * [R7-P4.4E.11C.0C.0a.4.2 §5·§6·§61·§62] **같은 transaction 안에서** barrier 를
 * 읽는다.
 *
 *   `await tombstone.get()` 뒤에 `await ref.set()` 을 하는 것은 race closure 가
 *   아니다. 그 사이에 탈퇴 freeze 가 commit 되면 "barrier 가 먼저 섰는데
 *   그 뒤의 create 가 성공"하는 창이 열린다.
 *
 *   transaction 안에서 읽으면 그 문서가 **read set** 에 들어간다. freeze
 *   transaction 이 같은 문서를 쓰면 이 transaction 은 ABORTED 로 재시도되고,
 *   재시도에서는 barrier 를 보게 된다. 그래서 create 가 0 이 된다.
 *
 *   [§8·§60] 읽기 실패는 "barrier 없음"이 아니다. UNKNOWN 을 false 로 바꾸지
 *   않으려면 그냥 던져야 한다 — Firestore SDK 가 그렇게 동작하므로 삼키지
 *   않는 것으로 충분하다. 호출부는 trigger 면 재시도, callable 이면
 *   retryable 오류로 수렴한다.
 *
 * @param {FirebaseFirestore.Transaction} tx 진행 중인 transaction
 * @param {string} uid 검사 대상 계정
 * @return {Promise<boolean>} barrier 가 존재하는가
 */
async function srvDeletionBarrierExistsInTx(
  tx: FirebaseFirestore.Transaction,
  uid: string
): Promise<boolean> {
  if (typeof uid !== "string" || uid.length === 0 ||
      uid.includes("/") || uid.includes("..")) {
    // 형식이 이상하면 barrier 판정을 할 수 없다 — 없다고 단정하지 않는다.
    return true;
  }
  const snap = await tx.get(
    db.collection(ACCOUNT_DELETION_TOMBSTONE_COL).doc(uid));
  return snap.exists;
}

/**
 * [§27·§31] 탈퇴 freeze 가 선 계정의 재생성 write 를 거부한다.
 *
 *   cleanup 이 성공해도 같은 사용자의 **다른 기기**가 곧바로 같은 행을 다시
 *   만들 수 있으면 cleanup hard gate 만으로는 닫히지 않는다. 그 writer 들은
 *   이미 `users/{uid}` 를 읽고 있으므로, 추가 조회 없이 같은 snapshot 으로
 *   막는다.
 *
 * @param {FirebaseFirestore.DocumentData | undefined} data user 문서 데이터
 */
function srvAssertNotDeletingAccount(
  data: FirebaseFirestore.DocumentData | undefined
): void {
  if ((data?.["accountStatus"] as string | undefined) ===
      ACCOUNT_STATUS_DELETING) {
    throw new HttpsError(
      "failed-precondition", "탈퇴 처리 중인 계정입니다.");
  }
}

/**
 * [RESTRICTION-COMMITMENT-GUARD] 노쇼 제재(restrictedUntil) 중이면 **새 근무 약속**을 만들지 않는다.
 *
 *   정책(10-21): 제재 중 새 약속은 막고, 이미 확정된 근무의 이행(출근·퇴근·계약 서명)은 허용.
 *   지원(ApplyToTO)·초대 수락·근무 변경 수락은 이미 막고 있었다. 관리자 확정
 *   (ConfirmApplication·ApproveApplicationForReview)과 갱신 수락(AcceptRenewalProposal)은
 *   보지 않았다 — 그 길로 새 근무를 만든 뒤 출근할 수 있었다.
 *   판정 재료는 **쓰기와 같은 트랜잭션**에서 읽은 users 문서다.
 *   [SERVER-MERGE-1 2026-11-25] DEV 10-21 배포(Confirm 00086 · Approve 00012 · Renewal 00009)의 helper 를 그대로 옮겼다.
 *
 * @param {FirebaseFirestore.DocumentData|undefined} userData 트랜잭션에서 읽은 근로자 문서
 * @param {"worker"|"admin"} actor 누가 약속을 만들려 하나(문구만 다르다)
 */
function srvAssertNoRestrictionForNewCommitment(
  userData: FirebaseFirestore.DocumentData | undefined, actor: "worker" | "admin"
): void {
  const ru = userData?.["restrictedUntil"];
  const untilMs = ru && typeof ru.toMillis === "function" ? ru.toMillis() as number : null;
  if (untilMs == null || untilMs <= Date.now()) return;
  // [12-06 감사7 F7-09] restrictedUntil 은 노쇼 자동 제재만이 아니라 관리자 수동 제한(restrictionSource)도 쓴다 —
  //   출처를 단정하지 않는 '이용 제한'으로 말한다.
  throw new HttpsError("failed-precondition", actor === "admin" ?
    "이용 제한 중인 근로자에게는 새 근무를 확정할 수 없습니다. 제한이 끝난 뒤 다시 시도해 주세요." :
    "이용 제한 기간에는 새 근무를 받을 수 없습니다. 제한이 끝난 뒤 다시 시도해 주세요.",
    {code: "WORKER_RESTRICTED", restrictedUntilMs: untilMs});
}

/**
 * [R7-P4.4E.11C.0C.0b §1·§16·§17] **commit 시점** 계정 freeze fence.
 *
 *   `srvAssertNotDeletingAccount` 는 이미 읽은 snapshot 을 판정한다. 그런데
 *   그 snapshot 을 transaction **밖에서** 읽고 안에서 쓰면, 두 사건 사이에
 *   freeze 가 commit 돼도 그대로 쓰기가 성립한다.
 *
 *     T1 writer: accountStatus=active 읽음 (TX 밖)
 *     T2 freeze : deleting commit
 *     T1 writer: 새 Application/근무사실 commit        ← 금지 상태
 *
 *   그래서 **같은 transaction 의 read-set** 에 `users/{uid}` 를 넣는다.
 *   freeze transaction(`srvEnsureAccountDeletionTombstone`)이 그 문서를
 *   쓰므로, 경합하면 이 transaction 이 재시도되고 재시도에서 `deleting` 을
 *   다시 관측해 거부된다.
 *
 *   [§16] tombstone 을 추가로 읽지 않는다. 이유는 둘이다.
 *     · tombstone 과 `accountStatus='deleting'` 는 **같은 transaction** 에서
 *       세워진다(§1) — user 문서가 살아 있는 동안 둘은 어긋날 수 없다.
 *     · user 문서가 **사라진 뒤**(Auth-tail 구간)에는 여기서 `not-found` 로
 *       거부된다. 즉 그 구간도 tombstone read 없이 닫힌다. 없는 사람에게
 *       약속을 만들 수 없다는 것은 그 자체로 맞는 규칙이다.
 *
 *   [§18] freeze 거부는 server fault 가 아니라 정상 business rejection 이다.
 *
 * @param {FirebaseFirestore.Transaction} tx 실행 중인 transaction
 * @param {string} uid 대상 계정(호출자 또는 target 근로자)
 * @param {string} label 없을 때 쓸 주체 이름 — "사용자" | "근로자"
 * @return {Promise<FirebaseFirestore.DocumentData>} 그 시점 user 데이터
 */
async function srvAssertAccountNotFrozenInTx(
  tx: FirebaseFirestore.Transaction,
  uid: string,
  label: string
): Promise<FirebaseFirestore.DocumentData> {
  if (typeof uid !== "string" || uid.length === 0 ||
      uid.includes("/") || uid.includes("..")) {
    throw new HttpsError("invalid-argument", `${label} 식별자가 올바르지 않습니다.`);
  }
  const snap = await tx.get(db.collection("users").doc(uid));
  if (!snap.exists) {
    throw new HttpsError("not-found", `${label} 정보를 찾을 수 없습니다.`);
  }
  const data = snap.data() ?? {};
  srvAssertNotDeletingAccount(data);
  return data;
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  allowDuringAccountDeletion,
  onCall,
  ACCOUNT_DELETION_TOMBSTONE_COL,
  ACCOUNT_STATUS_DELETING,
  srvDeletionBarrierExistsInTx,
  srvAssertNotDeletingAccount,
  srvAssertNoRestrictionForNewCommitment,
  srvAssertAccountNotFrozenInTx,
};
