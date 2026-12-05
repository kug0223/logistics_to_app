// profile/account_deletion_final.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-04 S2-분할 · profile/account_deletion.ts 에서 나눔).
import * as admin from "firebase-admin";
import {
  ACCOUNT_DELETION_TOMBSTONE_COL,
  allowDuringAccountDeletion,
  onCall,
} from "../common/callable";
import {db} from "../common/firebase";
import {authKakaoSvc} from "../auth/kakao_service";
import {TAX_ID_COL} from "../common/tax_identity";
import {srvCountStaleOwnerBusinesses} from "./shared";
import {requireAuth} from "../common/guard";
import {
  srvEnsureAccountDeletionTombstone,
  srvAssertNoStaleOwnerBusiness,
  srvAssertAccountDeletionAllowed,
  srvCountDeletionDomainResidual,
  srvDeletionDomainCleared,
  srvCleanupDeletionOwnedPersonal,
  srvDeletionOwnedQueryTargets,
} from "./account_deletion";

/**
 * [§40·§65] user 문서 삭제 직전의 **잔존 확실성** 집계.
 *
 *   "삭제 함수를 호출했다"와 "남아 있지 않다"는 다른 사실이다. cleanup 과
 *   user 문서 삭제 사이에는 Storage sweep 과 사업장 정리가 들어가므로,
 *   그 사이에 새로 생긴 행이 있으면 여기서 잡힌다.
 *
 *   각 값은 **존재 여부 탐침**이다(`limit(1)`) — 정확한 잔존 수가 아니다.
 *   0 이면 없음, 1 이면 하나 이상 남음.
 */
type SrvPersonalResidual = {
  /** 0 또는 1 — 위치 기록 잔존. */
  locations: number;
  /** 0 또는 1 — 구성원 행 잔존. */
  members: number;
  /** 0 또는 1 — 근무가능일 문서 잔존. */
  availability: number;
  /** 0 또는 1 — 알림 잔존. */
  notifications: number;
  /** 0 또는 1 — 신뢰설정 문서 잔존. */
  trustSettings: number;
  /** 쿼리 실패 — 0 으로 해석하면 안 된다(§37). */
  queryFailed: boolean;
};

/**
 * [§40·§65] 개인 데이터 잔존을 직접 센다.
 *
 *   cleanup 집계를 믿지 않는다. cleanup 술어와 **같은 shape** 으로 다시
 *   읽는다 — 다른 field 를 쓰면 "치웠다"와 "남았다"가 서로 다른 것을 센다.
 *
 * @param {string} uid 계정 소유자
 * @return {Promise<SrvPersonalResidual>} 집계
 */
async function srvCountDeletionPersonalResidual(
  uid: string
): Promise<SrvPersonalResidual> {
  const out: SrvPersonalResidual = {
    locations: 0, members: 0, availability: 0,
    notifications: 0, trustSettings: 0, queryFailed: false,
  };
  try {
    const [loc, mem, av, notif, trust] = await Promise.all([
      db.collection("worker_locations")
        .where("userId", "==", uid).limit(1).get(),
      db.collectionGroup("members")
        .where("uid", "==", uid).limit(1).get(),
      db.collection("worker_availability").doc(uid).get(),
      db.collection("users").doc(uid)
        .collection("notifications").limit(1).get(),
      db.collection("trust_settings").doc(uid).get(),
    ]);
    out.locations = loc.size;
    out.members = mem.size;
    out.availability = av.exists ? 1 : 0;
    out.notifications = notif.size;
    out.trustSettings = trust.exists ? 1 : 0;
  } catch (e) {
    out.queryFailed = true;
    console.error(
      "[personalResidual] query failed — " +
      `code=${(e as {code?: unknown})?.code ?? "unknown"}`);
  }
  return out;
}

/**
 * [§40] identity 를 파괴해도 되는가 — 개인 데이터 기준.
 *
 * @param {SrvPersonalResidual} r 집계
 * @return {boolean} 잔존 0 임이 **확인**됐는가
 */
function srvDeletionPersonalCleared(r: SrvPersonalResidual): boolean {
  return !r.queryFailed && r.locations === 0 && r.members === 0 &&
    r.availability === 0 && r.notifications === 0 && r.trustSettings === 0;
}

/**
 * [§11] 계정 identity sentinel 을 지우기 위한 key.
 *
 *   sentinel id 는 uid 가 아니라 `{ciHash}_{role}` / `{fingerprint}_{role}`
 *   이다. 그래서 uid 만으로는 지울 수 없고, 계정 문서(또는 그 기록)에서
 *   먼저 key 를 복원해야 한다.
 */
type SrvDeletionIdentityKeys = {
  /**
   * key 출처를 **읽었는가**. false 면 "sentinel 이 없다"가 아니라
   * **모른다**는 뜻이다(§25). 모르면 파괴하지 않는다.
   */
  resolved: boolean;
  /** 내국인 CI 해시 (없을 수 있음 — 외국인·레거시). */
  ciHash?: string;
  /** 외국인 HMAC fingerprint (없을 수 있음). */
  foreignFingerprint?: string;
  /** sentinel id 에 들어가는 role. */
  role?: string;
};

/**
 * [§11] sentinel key 를 복원한다 — user 문서 → `deleted_accounts` 순.
 *
 *   `deleted_accounts` 는 PreData 가 `ciHash`·`foreignIdentityFingerprint`·
 *   `role` 을 그대로 기록해 둔다. 그래서 user 문서가 이미 지워진 재시도에서도
 *   같은 key 를 복원할 수 있다 — 기존 role 복구와 같은 패턴이다.
 *
 *   [§4] 이 함수는 `deleted_accounts` 를 **retention record 로서 읽기만**
 *   한다. 그 문서를 지우지 않는다 — 재가입 제한의 근거다.
 *
 * @param {string} uid 계정 소유자
 * @return {Promise<SrvDeletionIdentityKeys>} 복원 결과
 */
async function srvResolveDeletionIdentityKeys(
  uid: string
): Promise<SrvDeletionIdentityKeys> {
  const out: SrvDeletionIdentityKeys = {resolved: false};
  try {
    const userSnap = await db.collection("users").doc(uid).get();
    if (userSnap.exists) {
      const d = userSnap.data() ?? {};
      out.resolved = true;
      out.ciHash = d["ciHash"] as string | undefined;
      out.foreignFingerprint =
        d["foreignIdentityFingerprint"] as string | undefined;
      out.role = (d["role"] as string | undefined) ?? "USER";
      return out;
    }
    const recSnap = await db.collection("deleted_accounts")
      .where("uid", "==", uid).limit(1).get();
    if (!recSnap.empty) {
      const d = recSnap.docs[0].data();
      out.resolved = true;
      out.ciHash = d["ciHash"] as string | undefined;
      out.foreignFingerprint =
        d["foreignIdentityFingerprint"] as string | undefined;
      out.role = (d["role"] as string | undefined) ?? "USER";
    }
  } catch (e) {
    console.error(
      "[deletionIdentityKeys] resolve failed — " +
      `code=${(e as {code?: unknown})?.code ?? "unknown"}`);
  }
  return out;
}

/** [§11] 해제 대상 sentinel 문서 id (해당 없으면 null). */
type SrvDeletionSentinelIds = {
  /** `nativeIdentityFingerprints/{ciHash}_{role}` */
  native: string | null;
  /** `foreignIdFingerprints/{fingerprint}_{role}` */
  foreign: string | null;
};

/**
 * [§11] sentinel 문서 id 두 개를 만든다(해당 없으면 null).
 *
 *   role 제한은 기존 PreData 와 동일하게 USER·BUSINESS_ADMIN 뿐이다 —
 *   가입 시 그 두 role 만 sentinel 을 만든다.
 *
 * @param {SrvDeletionIdentityKeys} k 복원된 key
 * @return {SrvDeletionSentinelIds} sentinel id
 */
function srvDeletionSentinelIds(
  k: SrvDeletionIdentityKeys
): SrvDeletionSentinelIds {
  const roleOk = k.role === "USER" || k.role === "BUSINESS_ADMIN"; // srv-common-ok: 가입 슬롯 역할 구분(sentinel id) — 인가 아님
  return {
    native: roleOk && k.ciHash ? `${k.ciHash}_${k.role}` : null,
    foreign: roleOk && k.foreignFingerprint ?
      `${k.foreignFingerprint}_${k.role}` : null,
  };
}

/** [§12·§13] PreData 가 책임지던 상태를 Final 이 다시 정리한 결과. */
type SrvIdentityStateCleanup = {
  /** 처리한 쿼리 대상 수(삭제 + 익명화). */
  targets: number;
  /** 세무 identity 문서 삭제 시도 여부. */
  taxDeleted: boolean;
  /** 해제한 sentinel 수. */
  sentinels: number;
  /** 실패한 작업 수. 0 이 아니면 파괴 금지. */
  failed: number;
  /** 열거/쿼리 실패 — "0건"이 아니다(§25). */
  queryFailed: boolean;
  /** sentinel key 를 복원하지 못했다 — UNKNOWN(§25). */
  identityUnresolved: boolean;
};

/**
 * [§5·§6·§7·§8] **Final 이 canonical cleanup authority 다.**
 *
 *   PreData 가 실패했든, 아예 호출되지 않았든(직접 Final 호출), 같은
 *   MUST_DELETE truth 를 여기서 다시 정리한다. 클라이언트의 호출 순서를
 *   correctness 근거로 쓰지 않는다.
 *
 *   [§8] PreData 는 early·best-effort cleanup 으로 남는다. 그 `failedOps` 는
 *   진단값이고, 삭제 완료의 근거가 아니다.
 *
 * @param {string} uid 계정 소유자
 * @param {SrvDeletionIdentityKeys} keys 복원된 sentinel key
 * @return {Promise<SrvIdentityStateCleanup>} 집계
 */
async function srvCleanupDeletionOwnedIdentityState(
  uid: string,
  keys: SrvDeletionIdentityKeys
): Promise<SrvIdentityStateCleanup> {
  const out: SrvIdentityStateCleanup = {
    targets: 0, taxDeleted: false, sentinels: 0,
    failed: 0, queryFailed: false, identityUnresolved: !keys.resolved,
  };
  if (!uid || uid.includes("/")) {
    out.failed = 1;
    return out;
  }

  // 1. 쿼리 대상 — 삭제/익명화 모두 같은 술어로 수렴한다.
  for (const t of srvDeletionOwnedQueryTargets()) {
    try {
      let more = true;
      while (more) {
        const snap = await db.collection(t.col)
          .where(t.field, "==", uid).limit(100).get();
        if (snap.empty) break;
        more = snap.docs.length === 100;
        const batch = db.batch();
        for (const doc of snap.docs) {
          if (t.patch === null) batch.delete(doc.ref);
          else batch.update(doc.ref, t.patch);
        }
        await batch.commit();
      }
      out.targets++;
    } catch (e) {
      out.failed++;
      out.queryFailed = true;
      console.error(
        `[identityStateCleanup] ${t.col}.${t.field} failed — ` +
        `code=${(e as {code?: unknown})?.code ?? "unknown"}`);
    }
  }

  // 2. 세무 identity — active profile 이다.
  //    [§18] 보존되는 급여·세무 **증빙**과 다르다. 그 증빙은 건드리지 않는다.
  try {
    await db.collection(TAX_ID_COL).doc(uid).delete();
    out.taxDeleted = true;
  } catch (e) {
    out.failed++;
    console.error(
      "[identityStateCleanup] taxIdentities failed — " +
      `code=${(e as {code?: unknown})?.code ?? "unknown"}`);
  }

  // 3. identity sentinel — 남으면 **재가입이 영구히 막힌다.**
  //
  //    PreData 는 이 삭제를 inner try + console.warn 으로 삼켰고
  //    `failedOps` 에도 넣지 않았다. 즉 실패가 어디에도 드러나지 않은 채
  //    계정이 사라지고, 그 사람의 CI/외국인등록번호는 영원히 점유된다.
  //    잔류물 문제가 아니라 **실제 사람이 다시 가입할 수 없게 되는** 문제다.
  //
  //    [§4] `deleted_accounts`(재가입 제한 record)와 섞지 않는다. 그것은
  //    보존 대상이고, 이것은 해제 대상이다.
  if (keys.resolved) {
    const ids = srvDeletionSentinelIds(keys);
    const pairs: {col: string; id: string | null}[] = [
      {col: "nativeIdentityFingerprints", id: ids.native},
      {col: "foreignIdFingerprints", id: ids.foreign},
    ];
    for (const p of pairs) {
      if (!p.id) continue;
      try {
        await db.collection(p.col).doc(p.id).delete();
        out.sentinels++;
      } catch (e) {
        out.failed++;
        console.error(
          `[identityStateCleanup] ${p.col} failed — ` +
          `code=${(e as {code?: unknown})?.code ?? "unknown"}`);
      }
    }
  }

  return out;
}

/** [§24·§25] PreData 소관 상태의 잔존 확실성. */
type SrvIdentityStateResidual = {
  /** 아직 술어에 걸리는 쿼리 대상 수(삭제 대상 + 익명화 누락 합). */
  queryRows: number;
  /** 세무 identity 문서가 남아 있는가. */
  taxIdentity: number;
  /** 남아 있는 sentinel 수. */
  sentinels: number;
  /** 쿼리 실패 — 0 으로 해석하면 안 된다(§25). */
  queryFailed: boolean;
  /** sentinel key 미복원 — UNKNOWN(§25). */
  identityUnresolved: boolean;
};

/**
 * [§24·§25] 같은 술어로 직접 다시 센다.
 *
 *   [§22] member_invitations 의 불변식은 "문서 0"이 아니다. 삭제 대상
 *   (`targetUid == uid`)이 0 이고, 보존되는 초대에서 삭제 대상자의 직접
 *   개인정보(`invitedBy == uid`)가 0 이면 된다. 익명화가 그 field 를
 *   제거하므로 두 조건 모두 같은 쿼리로 확인된다.
 *
 * @param {string} uid 계정 소유자
 * @param {SrvDeletionIdentityKeys} keys 복원된 sentinel key
 * @return {Promise<SrvIdentityStateResidual>} 집계
 */
async function srvCountDeletionIdentityResidual(
  uid: string,
  keys: SrvDeletionIdentityKeys
): Promise<SrvIdentityStateResidual> {
  const out: SrvIdentityStateResidual = {
    queryRows: 0, taxIdentity: 0, sentinels: 0,
    queryFailed: false, identityUnresolved: !keys.resolved,
  };
  try {
    const targets = srvDeletionOwnedQueryTargets();
    const snaps = await Promise.all(
      targets.map((t) => db.collection(t.col)
        .where(t.field, "==", uid).limit(1).get())
    );
    out.queryRows = snaps.reduce((n, s) => n + s.size, 0);
    const taxSnap = await db.collection(TAX_ID_COL).doc(uid).get();
    out.taxIdentity = taxSnap.exists ? 1 : 0;
    if (keys.resolved) {
      const ids = srvDeletionSentinelIds(keys);
      const checks: Promise<FirebaseFirestore.DocumentSnapshot>[] = [];
      if (ids.native) {
        checks.push(db.collection("nativeIdentityFingerprints")
          .doc(ids.native).get());
      }
      if (ids.foreign) {
        checks.push(db.collection("foreignIdFingerprints")
          .doc(ids.foreign).get());
      }
      const sentinelSnaps = await Promise.all(checks);
      out.sentinels = sentinelSnaps.filter((s) => s.exists).length;
    }
  } catch (e) {
    out.queryFailed = true;
    console.error(
      "[identityStateResidual] query failed — " +
      `code=${(e as {code?: unknown})?.code ?? "unknown"}`);
  }
  return out;
}

/**
 * [§24·§25] identity 를 파괴해도 되는가 — PreData 소관 기준.
 *
 *   `identityUnresolved` 는 "sentinel 이 없다"가 아니라 **모른다**다.
 *   모르는 상태로 계정을 지우면, 남은 sentinel 때문에 그 사람이 다시
 *   가입할 수 없게 되고 되돌릴 주인도 없다. 그래서 막는다.
 *
 * @param {SrvIdentityStateResidual} r 집계
 * @return {boolean} 잔존 0 임이 **확인**됐는가
 */
function srvDeletionIdentityCleared(r: SrvIdentityStateResidual): boolean {
  return !r.queryFailed && !r.identityUnresolved &&
    r.queryRows === 0 && r.taxIdentity === 0 && r.sentinels === 0;
}

/** [R7-P4.4E.11C §50] account-owned Storage 정리 집계. */
type SrvAccountStorageSweep = {
  /** 열거된 object 수. */
  listed: number;
  /** 삭제 성공(없던 것 포함 — §16 not-found 는 성공 동치). */
  deleted: number;
  /** 실제 실패 수. 목록 조회 실패도 포함한다. */
  failed: number;
  /** 삭제 후 재조회한 잔존 수. **-1 = 알 수 없음**(조회 실패). */
  residual: number;
  /** 열거 자체가 실패했는가 — "0건"과 구별하기 위해 따로 둔다. */
  listFailed: boolean;
};

/**
 * [R7-P4.4E.11C §13·§15·§16·§17·§18·§39·§49] 계정 소유 Storage 를 비운다.
 *
 *   왜 account 전용인가: 범용 prefix 삭제기를 만들면 호출부마다 "어디까지가
 *   내 것인가"를 다시 판단하게 된다. 이 함수의 권위는 하나뿐이다 —
 *   서버가 `request.auth.uid` 로 만든 **`users/{uid}/` exact prefix**.
 *
 *   [§39] cross-user 안전: `users/abc/` 와 `users/abc2/` 를 섞지 않으려면
 *   구분자까지 포함한 접두가 필요하다. 열거 결과에도 같은 접두를 다시
 *   확인한다 — 목록 API 를 믿고 지우지 않는다.
 *
 *   [§15] **ERROR ≠ ZERO.** 목록 조회가 실패하면 "지울 파일이 없다"가
 *   아니다. `listFailed` 로 분리하고 `failed` 를 올린다.
 *
 *   [§17] 삭제 API 성공만 믿지 않는다. 끝에 같은 접두를 **다시 열거**해
 *   실제 잔존 수를 센다. 조회가 실패하면 `residual = -1`(알 수 없음)이고,
 *   호출부는 그것을 성공으로 해석하면 안 된다.
 *
 *   [§18] `getFiles({prefix})` 는 `autoPaginate` 기본값이 true 라 전 페이지를
 *   돌려준다(@google-cloud/storage 7.x). 그래서 수동 `nextPageToken` 이
 *   필요 없다 — 대신 `autoPaginate: false`/`maxResults` 를 **주지 않는다**는
 *   것이 계약이다. 주면 일부 페이지만 지우고 성공이라 말하게 된다.
 *
 *   [§38] bankbook 교체 cleanup 과 달리 current 보호가 없다. 목표가
 *   "account-owned Storage = 0" 이므로 current 신분증·통장사본·프로필도
 *   삭제 대상이다.
 *
 *   [§51] 로그에 전체 경로·전체 uid 를 남기지 않는다 — scope 라벨과 수치만.
 *   GCS 오류 메시지에는 전체 object 경로가 들어 있어 `${e}` 를 그대로 찍으면
 *   그게 로그로 새어 나간다([LOG-PATH-UID-EXPOSURE] 를 넓히지 않는다).
 *
 * @param {string} uid 계정 소유자
 * @return {Promise<SrvAccountStorageSweep>} 집계
 */
async function srvSweepAccountOwnedStorage(
  uid: string
): Promise<SrvAccountStorageSweep> {
  const out: SrvAccountStorageSweep = {
    listed: 0, deleted: 0, failed: 0, residual: -1, listFailed: false,
  };
  // 안전하지 않은 uid 로는 아무것도 지우지 않는다 — prefix 가 넓어질 수 있다.
  if (typeof uid !== "string" || uid.length === 0 ||
      uid.includes("/") || uid.includes("..")) {
    out.failed++;
    console.error("[accountStorageSweep] uid 형식이 안전하지 않다 — 삭제 0");
    return out;
  }
  const scope = `users/${uid.slice(0, 4)}…/`;
  const prefix = `users/${uid}/`;
  const bucket = admin.storage().bucket();

  let files: Array<{name: string; delete: (o?: unknown) => Promise<unknown>}>;
  try {
    [files] = await bucket.getFiles({prefix}) as unknown as [typeof files];
  } catch (e) {
    out.listFailed = true;
    out.failed++;
    console.error(
      `[accountStorageSweep] 목록 조회 실패 scope=${scope} ` +
      `code=${(e as {code?: unknown})?.code ?? "unknown"}`);
    return out;
  }
  out.listed = files.length;

  for (const f of files) {
    // [§39] 목록 결과도 다시 본다. 접두가 다르면 남의 것이다 — 지우지 않는다.
    if (!f.name.startsWith(prefix)) {
      out.failed++;
      console.error(`[accountStorageSweep] 접두 밖 object 발견 scope=${scope}`);
      continue;
    }
    try {
      // [§16] 이미 없는 것은 목표 상태와 같다 — 성공 동치.
      await f.delete({ignoreNotFound: true});
      out.deleted++;
    } catch (e) {
      out.failed++;
      console.warn(
        `[accountStorageSweep] 삭제 실패 scope=${scope} ` +
        `code=${(e as {code?: unknown})?.code ?? "unknown"}`);
    }
  }

  // [§17] 최종 재열거 — 삭제 결과가 아니라 실제 상태를 본다.
  try {
    const [again] = await bucket.getFiles({prefix}) as unknown as [typeof files];
    out.residual = again.filter((f) => f.name.startsWith(prefix)).length;
  } catch (e) {
    out.listFailed = true;
    out.failed++;
    out.residual = -1; // 알 수 없음 — 0 이 아니다
    console.error(
      `[accountStorageSweep] 재열거 실패 scope=${scope} ` +
      `code=${(e as {code?: unknown})?.code ?? "unknown"}`);
  }
  return out;
}

/**
 * [R7-P4.4E.11C §28·§85] 이 집계로 identity 파괴를 허용해도 되는가.
 *
 *   허용 조건은 하나다 — **account-owned Storage 가 실제로 0 임이 확인됨**.
 *   `failed > 0`, `listFailed`, `residual !== 0`(알 수 없음 포함) 중 하나라도
 *   있으면 user 문서도 Auth 도 지우지 않는다.
 *
 * @param {SrvAccountStorageSweep} s 집계
 * @return {boolean} identity 파괴로 넘어가도 되는가
 */
function srvAccountStorageCleared(s: SrvAccountStorageSweep): boolean {
  return s.failed === 0 && !s.listFailed && s.residual === 0;
}

// ─── callableDeleteAccountFinal ──────────────────────────────────────────────
// 탈퇴 최종 단계: Storage 정리(HARD GATE) → notifications → businesses
//   → users 문서 삭제 → Auth 삭제
// 반드시 callableDeleteAccountPreData / callableDeleteAccountApplications 완료 후 마지막에 호출
// (worker_locations 는 서버 개인 잔여 정리가 지운다)
//
// [CF-FINAL] 핵심 안전 보장:
//   · Admin SDK auth.deleteUser() 실행 전 모든 cleanup 완료 → 불완전 탈퇴 방지
//   · adminIds array-contains 쿼리로 복수 사업장 전체 처리 (기존 client단 단수 처리 한계 해소)
//   · auth_time 체크로 재인증 최근성 보장 (10분)
//   · 멱등 처리: 재시도 시 이미 삭제된 상태도 안전하게 진행
export const callableDeleteAccountFinal = onCall(
  allowDuringAccountDeletion({region: "asia-northeast3", enforceAppCheck: true, timeoutSeconds: 300}),
  async (request) => {
    const uid = requireAuth(request);
    // [R7-P4.4E.11C.0C.0a §5] PreData(BEGIN)와 **같은** precondition 을 쓴다.
    //   예전에는 이 검사들이 Final 안에만 인라인으로 있었다 — PreData 를
    //   BEGIN owner 로 승격하면서 정책을 복제하지 않고 공유한다. 세 검사
    //   모두 user 문서에 의존하지 않으므로 Final 재시도(user 문서 없음)에서도
    //   그대로 통과한다.
    await srvAssertAccountDeletionAllowed(
      uid, request.auth!.token as unknown as Record<string, unknown>);

    const userRef = db.collection("users").doc(uid);
    // 1. users 문서 조회 (role 파악 — BUSINESS_ADMIN 분기용)
    //    멱등: 이미 삭제된 경우 role = "" 로 진행
    //
    // [R7-P4.4E.11C.0C.0a.3 §38] 예전에는 이 조회가 worker_locations 삭제와
    //   `Promise.all` 로 묶여 있었다. 즉 **freeze 보다 앞에서** 개인 데이터를
    //   지우기 시작했다. Final 이 단독 호출되면 barrier 가 서기 전에 지우는
    //   셈이고, 그 창에서 다른 기기가 다시 만든 행은 cleanup 을 빠져나간다.
    //   개인 cleanup 전부를 freeze·domain gate 뒤로 옮겼다.
    const userSnap = await userRef.get();

    let role = userSnap.exists
      ? ((userSnap.data()!["role"] as string | undefined) ?? "")
      : "";

    // [BUG-01 FIX] 재시도 시 users 문서가 이미 삭제된 경우 → deleted_accounts에서 role 복구
    // 재시도 케이스: users 삭제 성공 → businesses 정리 실패 → Auth 삭제 실패 → 재시도
    //   이 시점에서 userSnap.exists = false → role = "" → BUSINESS_ADMIN 분기 미실행
    // 대응: PreData CF가 deleted_accounts.role을 저장하므로 여기서 참조 (uid 인덱스 활용)
    if (!userSnap.exists) {
      try {
        const deletedAccSnap = await db.collection("deleted_accounts")
          .where("uid", "==", uid)
          .limit(1)
          .get();
        if (!deletedAccSnap.empty) {
          role = (deletedAccSnap.docs[0].data()["role"] as string | undefined) ?? "";
          console.info(`callableDeleteAccountFinal: role recovered from deleted_accounts (${uid}): ${role}`);
        }
      } catch (e) {
        console.warn(`callableDeleteAccountFinal: role recovery from deleted_accounts failed (${uid}):`, e);
      }
    }

    // [R7-P4.4E.11C.0C.1 §3·§13·§14·§16] **검증된 Auth-tail.**
    //
    //   user 문서가 없고 tombstone 이 있다. 이 조합은 우연히 만들어지지
    //   않는다 — 그 uid 의 user 문서를 지울 수 있는 주인이 하나뿐이다.
    //
    //     · 클라이언트 delete: rules 가 tombstone 있을 때 거부
    //     · 클라이언트 create(재생성 후 재삭제): rules 가 거부
    //     · callableAbortForeignRegistration: registration_pending 만
    //       지운다 — freeze 된 계정은 deleting 이라 거부된다
    //     · tombstone 자체: user 문서가 살아 있을 때만 생성된다
    //
    //   그러므로 이 상태는 **Final 이 모든 pre-Auth gate 를 통과한 뒤
    //   user 문서를 지웠고, Auth 삭제만 실패했다**는 뜻이다.
    //
    //   [§13·§14·§24] 그래서 identity key 를 **다시 복원하지 못해도**
    //   막지 않는다. 그 단계는 이미 지나갔고, deleted_accounts 의 생존
    //   여부가 Auth-tail 완료 가능성을 결정하게 두지 않는다.
    //
    //   [§15] S2(user 문서 존재)는 false 다 — 전체 pipeline 을 다시 지난다.
    //   [§17] 나머지 gate(도메인·개인·Storage·사업장)는 그대로 실행한다.
    //   uid 쿼리만으로 판정되므로 context 가 필요 없고, 한 번 더 확인하는
    //   비용이 싸다. 파괴 지점도 그대로 하나씩이다.
    const authTailProven = !userSnap.exists &&
      (await db.collection(ACCOUNT_DELETION_TOMBSTONE_COL).doc(uid).get())
        .exists;
    if (authTailProven) {
      console.info(`[deleteAccountFinal] auth-tail proven (${uid})`);
    }

    // 1-A. [R7-P4.4E.11C.0C.0a §23·§24] freeze fail-safe.
    //
    //   freeze 의 owner 는 이제 PreData 다. 그러나 구버전 client·직접
    //   호출자·중간 crash 로 Final 이 **단독으로** 들어올 수 있다. 그때도
    //   barrier 없이 파괴를 시작하면 안 되므로 같은 helper 로 ensure 한다.
    //   PreData 와 같은 writer 를 쓰므로 drift 가 생기지 않는다.
    const tombstoneOk = await srvEnsureAccountDeletionTombstone(uid);
    if (!tombstoneOk) {
      return {success: false, partial: true, reason: "FIRESTORE_RETRYABLE"};
    }

    // 1-B. [§15~§23] **domain cleanup 완료를 서버가 직접 확인한다.**
    //
    //   이전에는 Final 이 "클라이언트가 Applications cleanup 을 호출했고
    //   잘 됐을 것"이라는 전제 위에서 identity 를 파괴했다. 그런데
    //   Applications 는 실패 수를 반환하지 않고, 클라이언트는 그 응답을
    //   읽지도 않았다. 그래서 cleanup 이 일부 실패해도 Final 은 그대로
    //   user 문서와 Auth 를 지웠다 — 살아 있는 지원서·확정 근무가 주인
    //   없는 상태로 남는다.
    //
    //   [§16] 이 검사는 "cleanup 이 성공했는가"를 추측하지 않는다.
    //   **아직 살아 있는 삭제 대상 관계가 있는가**를 직접 센다. 그래서
    //   §23 의 "Final 만 직접 호출"하는 경로도 안전해진다.
    const domainResidual = await srvCountDeletionDomainResidual(uid);
    console.info(
      `[deleteAccountFinal] domain residual apps=${domainResidual.applications} ` +
      `att=${domainResidual.attendance} schedReq=${domainResidual.scheduleRequests} ` +
      `payReq=${domainResidual.paymentRequests} queryFailed=${domainResidual.queryFailed}`);
    if (!srvDeletionDomainCleared(domainResidual)) {
      // [§19·§20] 쿼리 실패도 "0"이 아니다. 어느 쪽이든 identity 파괴 금지.
      //   raw application id 를 클라이언트에 노출하지 않는다.
      return {
        success: false,
        partial: true,
        reason: "DOMAIN_CLEANUP_INCOMPLETE",
      };
    }

    // 2. [R7-P4.4E.11C.0C.0a.3 §5·§33·§38] **계정 귀속 개인 데이터는 hard gate 다.**
    //
    //   이전에는 위치·구성원·신뢰설정·알림이 각자 흩어진 best-effort 블록이었고,
    //   전부 `console.error` 로 끝났다. 그리고 그 뒤에서 user 문서와 Auth 를
    //   지웠다. 그러면 남은 개인정보에 **주인이 없다** — 본인은 인증할 수
    //   없어 CF 를 다시 호출하지 못하고, 전역 sweeper 는 만들지 않는 것이
    //   이 프로젝트의 원칙이다. 즉 실패 한 번이 영구 잔류가 된다.
    //
    //   `worker_availability` 는 애초에 **어느 단계에서도 지우지 않았다.**
    //   거주 시/군과 근무가능일 달력이 계정과 함께 사라지지 않았다.
    //
    //   [§36] 이미 없는 문서는 성공 동치다. [§37] 열거 실패는 "0건"이 아니다.
    const personalCleanup = await srvCleanupDeletionOwnedPersonal(uid);
    console.info(
      `[deleteAccountFinal] personal cleanup loc=${personalCleanup.locations} ` +
      `members=${personalCleanup.members} av=${personalCleanup.availability} ` +
      `notif=${personalCleanup.notifications} ` +
      `trust=${personalCleanup.trustSettings} ` +
      `failed=${personalCleanup.failed} ` +
      `queryFailed=${personalCleanup.queryFailed}`);
    if (personalCleanup.failed > 0) {
      // [§33·§34] 기존 reason 재사용 — 제품 UI 는 cleanup 종류를 알 필요가 없다.
      return {success: false, partial: true, reason: "FIRESTORE_RETRYABLE"};
    }

    // 2-B. [R7-P4.4E.11C.0C.0a.4 §5·§6·§8] **PreData 소관도 Final 이 보증한다.**
    //
    //   PreData 는 8개 cleanup 을 `Promise.allSettled` 로 돌린 뒤
    //   `{success: true, failedOps}` 를 반환한다. 클라이언트는 그 failedOps 를
    //   `debugPrint` 만 한다. 즉 **실패해도 아무도 멈추지 않았다.**
    //   그리고 sentinel 삭제 두 건은 allSettled 밖의 inner try 라서
    //   failedOps 에조차 들어가지 않았다.
    //
    //   그래서 "PreData 가 먼저 호출된다"를 correctness 근거로 쓰지 않는다
    //   (§5). PreData 0회로 Final 만 직접 호출돼도 같은 결론이 나와야 한다
    //   (§6). 같은 목록(srvDeletionOwnedQueryTargets)을 여기서 다시 돈다.
    const identityKeys = await srvResolveDeletionIdentityKeys(uid);
    const identityCleanup =
      await srvCleanupDeletionOwnedIdentityState(uid, identityKeys);
    console.info(
      "[deleteAccountFinal] identity cleanup " +
      `targets=${identityCleanup.targets} ` +
      `tax=${identityCleanup.taxDeleted} ` +
      `sentinels=${identityCleanup.sentinels} ` +
      `failed=${identityCleanup.failed} ` +
      `queryFailed=${identityCleanup.queryFailed} ` +
      `unresolved=${identityCleanup.identityUnresolved}`);
    if (identityCleanup.failed > 0) {
      return {success: false, partial: true, reason: "FIRESTORE_RETRYABLE"};
    }

    // [ALFIT-AUTH-KAKAO-ONBOARDING.1 §2.9 · 판정278 §2] 새 계정의 identity 상태 — 역할 슬롯 해제와
    //   재가입 제한(블랙 영구 · 아니면 정확 30일)을 **같은 거래**에서 기록한다. 제한이 저장되기 전에
    //   슬롯을 풀지 않는다. 링크·proof 는 Auth 삭제 뒤(아래)에 지운다 — 그 전까지는 문서 없는
    //   deleting 계정의 카카오 로그인 → 삭제 재개 열쇠다. 옛 계정이면 applicable=false.
    const newIdentityCleanup = await authKakaoSvc.cleanupNewIdentityState(uid);
    console.info(
      "[deleteAccountFinal] new identity cleanup " +
      `applicable=${newIdentityCleanup.applicable} failed=${newIdentityCleanup.failed}`);
    if (newIdentityCleanup.failed > 0) {
      return {success: false, partial: true, reason: "FIRESTORE_RETRYABLE"};
    }

    // 3. [R7-P4.4E.11C §0·§13·§28·§34] **account-owned Storage 는 HARD GATE 다.**
    //
    //   이전 순서는 이랬다.
    //     users 문서 삭제 → Storage sweep → Auth 삭제
    //   그리고 sweep 안에는 이런 주석이 있었다 —
    //     "continue — 파일 고아 잔류는 허용, Auth 삭제 우선".
    //
    //   그래서 민감 파일이 남아도 탈퇴는 성공으로 끝났고, 그때 남은 것은
    //   object 뿐이었다. 가리키는 포인터도, `bankbookCleanupPendingPaths`
    //   같은 cleanup 주인도, 재시도할 경로도 user 문서와 함께 사라졌다.
    //   게다가 `files.length === 0` 과 목록 조회 실패가 구별되지 않아,
    //   열거가 실패하면 "지울 것이 없다"로 읽혔다.
    //
    //   순서를 뒤집는다. Storage 가 **실제로 0** 임을 재열거로 확인한 뒤에만
    //   identity 를 파괴한다. 확인 전에는 user 문서를 지우지 않는다 —
    //   그 문서가 cleanup 주인과 현재 포인터의 owner 이기 때문이다.
    //
    //   [§29·§30·§31] 실패는 터미널 오류가 아니라 **재시도 가능한 미완료**다.
    //   일부가 이미 지워진 상태에서 사용자를 정상 서비스로 되돌리면 서류
    //   일부가 사라진 계정을 그대로 쓰게 된다. 그래서 세션·로컬 상태를
    //   유지한 채 "다시 시도"로 수렴시킨다
    //   (`callableAbortForeignRegistration` 의 STORAGE_RETRYABLE 과 같은 계약).
    const accSweep = await srvSweepAccountOwnedStorage(uid);
    console.info(
      `[deleteAccountFinal] storage listed=${accSweep.listed} ` +
      `deleted=${accSweep.deleted} failed=${accSweep.failed} ` +
      `residual=${accSweep.residual} listFailed=${accSweep.listFailed}`);
    if (!srvAccountStorageCleared(accSweep)) {
      // [§28] user 문서 삭제 0 / Auth 삭제 0 — 주인이 남아야 재시도가 된다.
      return {
        success: false,
        partial: true,
        reason: "STORAGE_RETRYABLE",
        residual: accSweep.residual,
      };
    }

    // 5. BUSINESS_ADMIN 사업장 정리
    //    [M-01 수정] adminIds array-contains 쿼리 → 복수 사업장 전체 처리
    //    (기존 클라이언트: businessId 단수 필드만 → 공동 관리 사업장 누락 버그)
    // [R7-P4.4E.11C.0C.0a.2 §5·§15·§16] **사업장 정리는 hard gate 다.**
    //
    //   예전에는 실패를 삼키고 "사업장 정리 부분 실패도 Auth 삭제는 진행"
    //   했다. 그런데 이 정리는 부가 작업이 아니다 — 관리자 권한과 사업장
    //   소유관계를 **종료하는** canonical mutation 이다.
    //
    //   삼키면 두 가지가 남는다.
    //     · 단독 관리자인데 비활성화가 실패 → 주인 없는 사업장이 계속
    //       활성 상태로 남아 근로자가 지원할 수 있다
    //     · 공동 관리자인데 제거가 실패 → 탈퇴한 uid 가 adminIds 에 남는다
    //
    //   게다가 그 뒤에 user 문서를 지우면 재시도에서 role 을 잃는다
    //   (`deleted_accounts` 도 없으면 role = "" → 이 블록 자체를 건너뛴다).
    //   그래서 실패한 정리를 **영구히 끝낼 수 없다.**
    //
    //   [§12] 이미 성공한 사업장은 되돌리지 않는다. 비활성화는
    //   `deactivatedAt` 존재로, 공동관리자 제거는 `arrayRemove` 와
    //   `array-contains` 쿼리로 멱등하므로 재시도가 수렴한다.
    //
    //   [§15·§16] 쿼리 실패도 개별 update 실패도 같은 catch 로 떨어진다 —
    //   "사업장 0개"와 "모르겠다"를 구별할 수 없으므로 둘 다 차단한다.
    let bizCleanupFailed = false;
    // srv-common-ok: 자기 계정 종류로 탈퇴 차단 항목을 고른다 — 인가 아님
    if (role === "BUSINESS_ADMIN" || role === "SUPER_ADMIN") {
      try {
        const bizSnap = await db
          .collection("businesses")
          .where("adminIds", "array-contains", uid)
          .get();

        for (const bizDoc of bizSnap.docs) {
          if (bizDoc.data()["deactivatedAt"]) continue; // 이미 비활성화 — 멱등
          const adminIds =
            (bizDoc.data()["adminIds"] as string[] | undefined) ?? [];
          const isSoleAdmin =
            adminIds.length === 1 && adminIds.includes(uid); // srv-common-ok: 유일 관리자 사업장 판정(정리 대상) — 인가 아님

          if (isSoleAdmin) {
            // 단독 관리자 → 사업장 비활성화
            // onBusinessDeactivated CF가 활성 TO CLOSED + PENDING 지원서 처리를 자동으로 수행
            await bizDoc.ref.update({
              deactivatedAt: admin.firestore.FieldValue.serverTimestamp(),
            });
          } else {
            // 공동 관리자 → adminIds에서 본인 uid만 제거
            await bizDoc.ref.update({
              adminIds: admin.firestore.FieldValue.arrayRemove(uid),
            });
          }
        }
      } catch (e) {
        bizCleanupFailed = true;
        console.error(`callableDeleteAccountFinal: Businesses cleanup failed (${uid}):`, e);
        // [§5] 삼키지 않는다 — 아래 gate 에서 identity destruction 을 막는다
      }
    }

    // 5-A. [§5·§6] identity destruction 직전 hard gate
    //
    //   invariant: business cleanup 완전 성공 < user 문서 삭제 < Auth 삭제
    //
    //   여기서 멈추면 tombstone·`accountStatus: "deleting"`·user 문서·Auth 가
    //   모두 그대로다. 그래서 다음 호출이 role 을 다시 읽어 같은 사업장을
    //   다시 집어 끝낼 수 있다. 재시도 권위를 남겨두는 것이 요점이다.
    if (bizCleanupFailed) {
      return {success: false, partial: true, reason: "FIRESTORE_RETRYABLE"};
    }

    // 5-A2. [R7-P4.4E.11C.1.2 §34·§35·§37·§58·§79] 정리를 **돌린 뒤** 다시 본다.
    //
    //   상단 precondition 이 같은 술어로 이미 막는다. 그런데 그 판정과 이
    //   지점 사이에서 공동 관리자가 빠지거나 추가될 수 있고(§58·§59), 상단
    //   판정이 본 것은 그때의 snapshot 이다. 그리고 이 다음 줄부터는 user
    //   문서와 Auth 를 지운다 — 되돌릴 수 없는 지점이다.
    //
    //   그래서 invariant 를 파괴 직전에 한 번 더 확인한다.
    //     활성으로 보이는 사업장 → 유효한 owner/signer 가 존재한다
    //
    //   [§80] 쿼리 실패는 0 이 아니다. 재시도 가능한 미완료로 남긴다.
    const staleOwnerResidual =
      await srvCountStaleOwnerBusinesses(uid, role);
    if (staleOwnerResidual.queryFailed) {
      return {success: false, partial: true, reason: "FIRESTORE_RETRYABLE"};
    }
    srvAssertNoStaleOwnerBusiness(staleOwnerResidual);

    // 5-B. [R7-P4.4E.11C.0C.0a.3 §40·§65] **잔존 확실성** — 파괴 직전 재확인.
    //
    //   "삭제 함수를 호출했다"와 "남아 있지 않다"는 다른 사실이다. cleanup 과
    //   이 지점 사이에는 Storage sweep 과 사업장 정리가 들어간다 — 수 초다.
    //   그 사이에 같은 사용자의 다른 기기나 관리자 동작으로 새 행이 생기면
    //   cleanup 집계는 여전히 `failed=0` 이다. 그래서 집계를 믿지 않고
    //   같은 술어로 다시 읽는다.
    const personalResidual = await srvCountDeletionPersonalResidual(uid);
    console.info(
      `[deleteAccountFinal] personal residual loc=${personalResidual.locations} ` +
      `members=${personalResidual.members} av=${personalResidual.availability} ` +
      `notif=${personalResidual.notifications} ` +
      `trust=${personalResidual.trustSettings} ` +
      `queryFailed=${personalResidual.queryFailed}`);
    if (!srvDeletionPersonalCleared(personalResidual)) {
      // [§37] 쿼리 실패도 0 이 아니다. 어느 쪽이든 identity 파괴 금지.
      return {success: false, partial: true, reason: "FIRESTORE_RETRYABLE"};
    }

    // 5-C. [R7-P4.4E.11C.0C.0a.4 §24·§25·§27] PreData 소관 잔존 확실성.
    //
    //   [§22] member_invitations 의 불변식은 "문서 0"이 아니다 — 받는 사람에게
    //   아직 의미가 있는 초대는 보존한다. 삭제 대상(`targetUid == uid`)이 0 이고
    //   보존 초대에 발신자 식별자(`invitedBy == uid`)가 0 이면 된다.
    //
    //   [§25] sentinel key 를 복원하지 못하면 "없다"가 아니라 **모른다**다.
    //   모르는 채 계정을 지우면 남은 sentinel 때문에 그 사람이 다시 가입할 수
    //   없게 되고, 그때는 되돌릴 주인이 없다.
    const identityResidual =
      await srvCountDeletionIdentityResidual(uid, identityKeys);
    console.info(
      "[deleteAccountFinal] identity residual " +
      `rows=${identityResidual.queryRows} ` +
      `tax=${identityResidual.taxIdentity} ` +
      `sentinels=${identityResidual.sentinels} ` +
      `queryFailed=${identityResidual.queryFailed} ` +
      `unresolved=${identityResidual.identityUnresolved}`);
    // [R7-P4.4E.11C.0C.1 §13·§24] 검증된 Auth-tail 에서는 identity key 를
    //   다시 복원하지 못해도 막지 않는다 — 이 gate 는 user 문서 삭제
    //   **앞**에 있으므로, 그 문서가 없다는 사실 자체가 이미 통과했다는
    //   증거다. `deleted_accounts` 가 사라져도 삭제를 끝낼 수 있어야 한다.
    //
    //   나머지 조건(쿼리 실패·잔존 행·tax·sentinel)은 그대로 본다 —
    //   "모르면 통과" 가 아니라 "이미 지나간 단계만 면제" 다.
    if (!srvDeletionIdentityCleared(identityResidual) &&
        !(authTailProven && identityResidual.identityUnresolved &&
          !identityResidual.queryFailed &&
          identityResidual.queryRows === 0 &&
          identityResidual.taxIdentity === 0 &&
          identityResidual.sentinels === 0)) {
      return {success: false, partial: true, reason: "FIRESTORE_RETRYABLE"};
    }

    // 6. [R7-P4.4E.11C §34·§37·§45] users 문서 삭제 (개인정보보호법 §21)
    //
    //   Storage 가 0 임이 확인된 뒤다. 그래서 이제 이 문서가 들고 있던
    //   cleanup 주인(`bankbookCleanupPendingPaths`·`idDocumentOrphanPaths`)이
    //   사라져도 괜찮다 — 남아 있는 물리적 책임이 없다.
    //
    //   [§45] 이 삭제가 실패하면 Auth 는 건드리지 않는다. 다음 호출은 빈
    //   prefix 를 성공으로 보고(§16) 여기까지 다시 와서 재시도한다.
    const newIdentityResidual = await authKakaoSvc.countNewIdentityResidual(uid);
    if (newIdentityResidual.applicable &&
        (newIdentityResidual.unknown || newIdentityResidual.residual !== 0)) {
      console.info("[deleteAccountFinal] new identity residual " +
        `residual=${newIdentityResidual.residual} unknown=${newIdentityResidual.unknown}`);
      return {success: false, partial: true, reason: "FIRESTORE_RETRYABLE"};
    }

    // [판정280 B280-02] 카카오 연결 해제 범위 — 링크가 남아 있는 지금(Auth 삭제 전) 계산한다.
    //   같은 카카오의 다른 역할 계정이 살아 있으면 앱은 SDK unlink 를 하면 안 된다. 옛 계정이면 null.
    const providerUnlink = await authKakaoSvc.providerUnlinkScope(uid);

    if (userSnap.exists) {
      let userDocFail = false;
      await userRef.delete().catch((e) => {
        userDocFail = true;
        console.error(`callableDeleteAccountFinal: user doc 삭제 실패 (${uid}):`, e);
      });
      if (userDocFail) {
        return {success: false, partial: true, reason: "FIRESTORE_RETRYABLE"};
      }
    }

    // 7. Firebase Auth 계정 삭제 (Admin SDK) — 마지막, 멱등
    //    auth.deleteUser()가 마지막이므로: 앞 단계 실패 시 사용자가 재시도 가능
    try {
      await admin.auth().deleteUser(uid);
    } catch (authErr: unknown) {
      const errCode = (authErr as {code?: string}).code;
      if (errCode === "auth/user-not-found") {
        // [§48] 목표 final truth 가 이미 만족됐다 — 멱등 OK
        console.info(`callableDeleteAccountFinal: Auth already deleted (${uid})`);
      } else {
        throw authErr; // 예상치 못한 오류 → 클라이언트 전달
      }
    }

    // [ALFIT-AUTH-KAKAO-ONBOARDING.1] Auth 삭제가 확인된 뒤에만 카카오 링크·proof 정리.
    //   실패해도 다음 카카오 로그인이 "Auth 없음 + 문서 없음" 을 보고 정리한다(재생성 0).
    await authKakaoSvc.cleanupAfterAuthDeleted(uid);

    return providerUnlink === null ? {success: true} : {success: true, providerUnlink};
  }
);
