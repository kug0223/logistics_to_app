// auth/legal.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import {
  sanitizeConsentEntries as tcSanitizeConsentEntries,
  allRequiredSatisfied as tcAllRequiredSatisfied,
  toDottedUpdate as tcToDottedUpdate,
  type ActiveLegalItem as TcActiveLegalItem,
} from "../terms_consent_payload";
import {
  legalRevisionId as lpRevisionId,
  contentHashOf as lpContentHashOf,
  evaluatePublish as lpEvaluatePublish,
  evaluateReconsent as lpEvaluateReconsent,
  isValidLegalToken as lpIsValidLegalToken,
  evaluateNoticePeriod as lpEvaluateNoticePeriod,
  composeEffectiveLegalItem as lpComposeEffectiveLegalItem,
  evaluateRequiredIntegrity as lpEvaluateRequiredIntegrity,
  requiredRevisionPointers as lpRequiredRevisionPointers,
  gateRequiredRevisions as lpGateRequiredRevisions,
  promoteDueUpcoming as lpPromoteDueUpcoming,
  placePublishedRevision as lpPlacePublishedRevision,
  type ProjectionItem as LpProjectionItem,
} from "../legal_publication";
import {
  srvInviteRecruitClosureBlock,
  srvInviteWindowClosed,
  srvIsLongTermInvite,
} from "../common/application";
import {srvResolveGuardShiftStart} from "../common/attendance";
import {onCall} from "../common/callable";
import {
  DOCUMENT_ACCESS_CONSENT_INVITE_V2,
  DOCUMENT_ACCESS_CONSENT_V4,
  srvConsentValidSameGeneration,
  srvConsentVersionReject,
  srvPrevConsentEvidence,
} from "../common/consent";
import {db} from "../common/firebase";
import {srvLegalReadiness, srvResolveLegalProjection} from "../common/legal";
import {APPLICANT_REVIEW_STATUSES, CONFIRMED_STATUSES} from "../common/statuses";
import {srvLegalTimeMs} from "../common/kst";
import {requireAuth, requireSuperAdmin} from "../common/guard";

// ── callableRecordTermsConsent ───────────────────────────
// [D1] 법적 타임스탬프(termsConsentAt)를 서버에서 강제 발급 — Charter: 법적 타임스탬프 CF 필수
// 클라이언트는 동의 여부(agreed)와 버전(version)만 전달, 시각은 Admin SDK serverTimestamp 사용
// 호출 시점: 가입 완료 직후 (Auth UID 확보 후)
export const callableRecordTermsConsent = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {consentRecord} = request.data as {
      consentRecord: Record<string, {agreed: boolean; version: string}>;
    };
    if (!consentRecord || typeof consentRecord !== "object" || Array.isArray(consentRecord)) {
      throw new HttpsError("invalid-argument", "consentRecord가 필요합니다.");
    }
    // [M-04-FIX] 항목 수·키 길이 제한 — 무제한 입력으로 Firestore 문서 크기 초과 방지
    const entries = Object.entries(consentRecord);
    if (entries.length > 20) {
      throw new HttpsError("invalid-argument", "consentRecord 항목이 너무 많습니다.");
    }

    const serverTime = admin.firestore.FieldValue.serverTimestamp();
    const userRef = db.collection("users").doc(callerUid);

    // [R7-LEGAL.1A] 저장은 **현재 활성 약관**에 비춰서만 한다.
    //   payload 를 그대로 믿으면 정의되지 않은 항목이 생기고, 사용자가 본
    //   적 없는 버전이 저장된다. 활성 목록은 SUPER_ADMIN 만 쓸 수 있는
    //   `app_settings/legal_terms` 가 유일한 출처다.
    const legalSnap = await db.collection("app_settings")
      .doc("legal_terms").get();
    // [R7-PAYROLL-POLICY.5A] 동의는 **시행 중인 판**에 대해서만 받는다.
    //
    //   고지만 된 예정 판에 미리 동의를 받으면, 그 판이 아직 당사자 간
    //   효력이 없는 동안 "무엇에 동의한 것인가" 가 불분명해진다. 예정 판이
    //   더 늦은 판으로 교체되면 그 동의는 어느 글도 가리키지 않는다.
    //   그래서 기준은 시행 중인 판 하나이고, 예정 판 버전을 보내면
    //   기존 규칙대로 `TERMS_VERSION_STALE` 로 거절된다.
    const nowMs = admin.firestore.Timestamp.now().toMillis();
    const activeItems: TcActiveLegalItem[] =
      srvResolveLegalProjection(legalSnap.data()?.items, nowMs).effective
        .map((i) => ({
          id: i.id,
          version: i.version,
          isRequired: i.isRequired,
          // [LEGAL-1B] 발행본 포인터. 아직 발행 경로를 거치지 않은 legacy
          //   항목은 (항목, 버전)으로 유도한다 — 같은 규칙이다.
          revisionId: i.revisionId,
        }));

    if (activeItems.length === 0) {
      // 활성 약관을 모르면 아무것도 저장하지 않는다. 비어 있는 기준으로
      // 저장하면 전부 "정의되지 않음" 이 되어 조용히 지워진다.
      throw new HttpsError(
        "failed-precondition",
        "TERMS_UNAVAILABLE 약관 정보를 불러오지 못했습니다. 잠시 후 다시 시도해 주세요."
      );
    }

    // ── [R7-PAYROLL-POLICY.5B.1] 발행본을 **여기서도** 확인한다 ──────
    //
    //   `.5B` 까지 이 writer 는 `legal_revisions` 를 한 번도 읽지 않았다.
    //   공개 목록의 버전 문자열만 비교했으므로, 포인터가 가리키는 발행본이
    //   사라졌거나 다른 항목·다른 버전을 가리켜도 동의가 그대로 기록됐다.
    //   그 기록의 `revisionId` 는 **존재하지 않는 글**을 가리킨다 — 사용자가
    //   무엇에 동의했는지 영구히 말할 수 없게 된다.
    //
    //   클라이언트가 막는 것으로는 부족하다. 동의는 법적 기록이고, 그
    //   기록을 만드는 쪽이 스스로 확인해야 한다.
    //
    //   읽는 것은 **필수 항목 중 포인터가 있는 것**뿐이다(최소 read).
    //   포인터가 없는 1B 이전 항목은 확인할 대상이 없으므로 통과시킨다 —
    //   막으면 옛 사용자 전원이 멈추고, 그 상태는 사용자가 만든 것이 아니다.
    //   읽을 대상과 판정은 모두 순수 함수가 정한다 — writer 안에 인라인으로
    //   두면 조건 하나를 `false` 로 바꿔도 아무 테스트가 깨지지 않는다.
    const requiredPointers = lpRequiredRevisionPointers(activeItems);
    const requiredRevisions = new Map<string, Record<string, unknown>>();
    if (requiredPointers.length > 0) {
      const revSnaps = await db.getAll(...requiredPointers.map((p) =>
        db.collection("legal_revisions").doc(p.revisionId)));
      for (const s of revSnaps) {
        if (s.exists) {
          requiredRevisions.set(s.id, s.data() as Record<string, unknown>);
        }
      }
    }
    const revisionGate = lpGateRequiredRevisions({
      pointers: requiredPointers,
      revisions: requiredRevisions,
    });
    if (!revisionGate.ok) {
      // mutation 0 — transaction 에 들어가기도 전에 멈춘다.
      throw new HttpsError(
        "failed-precondition",
        "LEGAL_REQUIRED_REVISION_MISMATCH 약관 원문을 확인할 수 없습니다. " +
        "잠시 후 다시 시도해 주세요.",
        {reason: revisionGate.reason, itemIds: revisionGate.itemIds});
    }

    // [TERMS-FIX] 재호출 보호 — 트랜잭션으로 전환:
    // (1) 이미 agreed=true인 항목을 agreed=false로 역설적 취소 차단
    // (2) termsConsentAt은 최초 동의 시에만 기록 — 재호출로 법적 타임스탬프 갱신 불가
    await db.runTransaction(async (tx) => {
      const userSnap = await tx.get(userRef);
      const existing = (userSnap.data()?.termsConsent ?? {}) as
        Record<string, {agreed?: unknown; version?: unknown}>;
      const existingConsentAt = userSnap.data()?.termsConsentAt;

      const {updates, staleVersions} = tcSanitizeConsentEntries({
        entries: entries as Array<[string, {agreed?: unknown;
          version?: unknown}]>,
        activeItems,
        existing,
      });

      if (staleVersions.length > 0) {
        // 사용자가 본 글과 지금 글이 다르다. 지금 버전으로 바꿔 저장하면
        // 보지 않은 글에 동의한 것이 된다 — 다시 받아야 한다.
        throw new HttpsError(
          "failed-precondition",
          "TERMS_VERSION_STALE 약관이 변경되었습니다. 다시 확인하고 동의해 주세요."
        );
      }

      // [R7-LEGAL.1A] 맵을 통째로 바꾸지 않는다. 예전 writer 는
      //   `{termsConsent: {...}}` 로 교체해서, 이번 호출에 없는 항목의
      //   동의 기록이 사라졌다. 경로 단위로 쓰면 건드리지 않은 항목이 남는다.
      const updateData: Record<string, unknown> =
        tcToDottedUpdate(updates, serverTime);

      // [R7-LEGAL.1A] 법적 타임스탬프는 **필수 약관이 전부 충족됐을 때만**
      //   찍는다. 예전에는 호출이 성공하기만 하면 찍혔다 — 전부 거부해도
      //   동의 시각이 생겼고, 외국인 가입은 그 값을 보고 active 로 올린다.
      if (!existingConsentAt &&
          tcAllRequiredSatisfied({activeItems, existing, updates})) {
        updateData.termsConsentAt = serverTime;
      }

      // [R7-LEGAL.1B] 증거는 **덧붙이기만** 한다.
      //
      //   projection(`users/{uid}.termsConsent`)은 "지금 상태"라서 재동의가
      //   오면 덮인다. 그것이 유일한 기록이면 과거에 무엇에 동의했는지가
      //   사라진다. 그래서 선택 하나하나를 사건으로 남긴다 — 이 컬렉션은
      //   클라이언트가 쓸 수 없고(rules), 여기서도 `create` 로만 쓴다.
      //
      //   같은 transaction 안에서 쓰므로 projection 과 증거가 갈라지지 않는다.
      for (const [itemId, value] of Object.entries(updates)) {
        const item = activeItems.find((i) => i.id === itemId);
        tx.create(userRef.collection("consentEvents").doc(), {
          itemId,
          revisionId: value.revisionId,
          version: value.version,
          agreed: value.agreed,
          agreedAt: serverTime,
          requiredAtConsentTime: item?.isRequired === true,
          source: typeof request.data?.source === "string" ?
            String(request.data.source).slice(0, 32) : "unspecified",
        });
      }

      if (Object.keys(updateData).length > 0) tx.update(userRef, updateData);
    });

    // [ALFIT-AUTH-KAKAO-ONBOARDING.1 §2.10 · 판정278 §4] 옛 외국인 가입의
    //   registration_pending/pending → active 전환 블록을 **닫았다.**
    //   새 계정은 callableCompleteSignup 이 KG·필수동의·identity 역할 슬롯·제한을
    //   한 거래에서 확인하고 active 로 만든다. 옛 pending QA 는 보존하되 자동 active 0
    //   (옛 가입 재개로 전용하지 않는다). 동의 기록 자체(위 거래)는 재동의 경로로 유지.

    // [R7-LEGAL.1B] 지금 다시 받아야 하는 것이 무엇인지 그대로 돌려준다.
    //   판정은 서버 한 곳에서만 한다 — 화면이 자기 기준을 따로 만들면
    //   "준비됨" 의 뜻이 두 개가 된다.
    const afterSnap = await userRef.get();
    const verdict = lpEvaluateReconsent({
      activeItems: activeItems.map((i): LpProjectionItem => ({
        id: i.id,
        version: i.version,
        revisionId: i.revisionId,
        isRequired: i.isRequired,
        isActive: true,
      })),
      consent: (afterSnap.data()?.termsConsent ?? {}) as Record<string, {
        agreed?: unknown; version?: unknown; revisionId?: unknown;
      }>,
    });

    return {success: true, reconsentRequired: verdict.required,
      optionalUnanswered: verdict.optionalUnanswered};
  }
);

// ── callablePublishLegalRevision ─────────────────────────
//
// [R7-LEGAL.1B] 약관 발행의 **유일한** writer.
//
//   예전에는 SUPER_ADMIN 이 `app_settings/legal_terms` 를 Firestore 로 직접
//   고쳤다. 그래서 이미 동의를 받은 version 의 본문을 그 자리에서 바꿀 수
//   있었고, 그 순간 과거 동의 증거가 무엇을 가리키는지 알 수 없게 됐다.
//
//   이제 발행은 두 가지를 한 transaction 에서 한다.
//     1. `legal_revisions/{itemId}__{version}` 을 **만든다**(고쳐 쓰지 않는다)
//     2. 공개 중인 목록(projection)이 그 발행본을 가리키게 한다
//
//   같은 version 에 다른 본문을 발행하려 하면 거절한다 — 본문을 바꾸려면
//   새 version 을 내야 한다. 그러면 "같은 version 이면 같은 글"이 시간이
//   지나도 참이 된다.
export const callablePublishLegalRevision = onCall(
  {region: "asia-northeast3", enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const callerUid = requireAuth(request);
    await requireSuperAdmin(callerUid, "약관 발행 권한이 없습니다.");

    const d = request.data as {
      itemId?: unknown; version?: unknown; title?: unknown;
      content?: unknown; isRequired?: unknown; isActive?: unknown;
      order?: unknown;
      // [R7-PAYROLL-POLICY.5A] 발행 ≠ 시행. 둘을 caller 가 명시한다.
      changeType?: unknown; effectiveAt?: unknown;
      // [.55] SA 가 화면에서 본 이 항목의 시행 예정 판 버전(없었으면 null). 보낸 경우만 비교한다(구 앱 호환).
      expectedUpcomingVersion?: unknown;
    };
    const itemId = String(d.itemId ?? "");
    const version = String(d.version ?? "");
    const content = typeof d.content === "string" ? d.content : "";
    const title = String(d.title ?? "").slice(0, 200);
    const reqEffectiveAtMs = typeof d.effectiveAt === "number" &&
      Number.isFinite(d.effectiveAt) ? d.effectiveAt : null;

    if (!lpIsValidLegalToken(itemId) || !lpIsValidLegalToken(version)) {
      throw new HttpsError("invalid-argument",
        "LEGAL_INVALID_IDENTITY 항목 id 와 버전 형식을 확인해 주세요.");
    }
    if (content.trim() === "") {
      throw new HttpsError("invalid-argument",
        "LEGAL_EMPTY_CONTENT 본문이 비어 있습니다.");
    }

    const revisionId = lpRevisionId(itemId, version);
    const revRef = db.collection("legal_revisions").doc(revisionId);
    const termsRef = db.collection("app_settings").doc("legal_terms");
    const hash = lpContentHashOf(content);
    let alreadyPublished = false;

    await db.runTransaction(async (tx) => {
      const [revSnap, termsSnap] = await Promise.all([
        tx.get(revRef), tx.get(termsRef),
      ]);

      const verdict = lpEvaluatePublish({
        itemId, version, content,
        existing: revSnap.exists ? {
          itemId,
          version,
          contentHash: String(revSnap.data()?.contentHash ?? ""),
        } : null,
      });
      if (!verdict.ok) {
        if (verdict.reason === "VERSION_REUSED") {
          throw new HttpsError("failed-precondition",
            "LEGAL_VERSION_REUSED 이미 발행된 버전의 본문은 바꿀 수 없습니다. " +
            "새 버전으로 발행해 주세요.");
        }
        throw new HttpsError("invalid-argument", `LEGAL_${verdict.reason}`);
      }

      // [.55] 같은 버전이면 같은 동의 의미여야 한다 — 본문만이 아니라 제목·필수 여부도.
      //   발행본(legal_revisions)에 기록된 값과 다르면 거절한다. 노출(isActive)·순서(order)는 보조 표시라 잠그지 않는다.
      //   1B 이전 발행본처럼 그 값이 없으면 비교하지 않는다.
      if (revSnap.exists) {
        const rv = revSnap.data() ?? {};
        const changed: string[] = [];
        if (typeof rv.title === "string" && rv.title !== title) changed.push("title");
        if (typeof rv.isRequired === "boolean" &&
          rv.isRequired !== (d.isRequired !== false)) changed.push("isRequired");
        if (changed.length > 0) {
          throw new HttpsError("failed-precondition",
            "LEGAL_VERSION_MEANING_CHANGED 이미 발행된 버전의 제목·필수 여부는 바꿀 수 없습니다. " +
            "새 버전으로 발행해 주세요.", {reason: "VERSION_MEANING_CHANGED", fields: changed});
        }
      }

      // ── [R7-PAYROLL-POLICY.5A] 발행 ≠ 시행 ────────────────────────
      //
      //   예전에는 이 transaction 이 발행본을 만들고 projection 을 **교체**
      //   했다. 그래서 발행하는 순간 모든 reader 가 새 판을 현재 약관으로
      //   말하고 전원 재동의가 걸렸다. service_terms 제3조 ② 가 약속한
      //   사전고지 기간을 표현할 자리가 아예 없었다.
      //
      //   이제 시행 중인 판은 base 에 남고, 새 판은 `upcoming` 에서 시행
      //   시각을 기다린다.
      const nowMs = admin.firestore.Timestamp.now().toMillis();

      // projection — 공개 중인 목록. base 는 **시행 중인 판**이다.
      const rawItems = termsSnap.data()?.items;
      let items: Array<Record<string, unknown>> =
        Array.isArray(rawItems) ? rawItems.map((x) => ({...x})) : [];

      // 먼저 시행 시각이 지난 예정 판을 올린다. 그래야 "이미 시행 중인
      // 판이 있는가" 와 다음 판의 고지기간이 같은 현재를 기준으로 계산된다.
      items = items.map((raw) => {
        const upRaw = raw["upcoming"];
        const up = upRaw != null && typeof upRaw === "object" &&
          !Array.isArray(upRaw) ? upRaw as Record<string, unknown> : null;
        return lpPromoteDueUpcoming({
          raw,
          upcomingEffectiveAtMs: up ? srvLegalTimeMs(up.effectiveAt) : null,
          nowMs,
        }).raw;
      });

      const at = items.findIndex((x) => String(x.id ?? "") === itemId);
      const hasExistingEffective = at >= 0 &&
        String(items[at].version ?? "") !== "";

      const notice = lpEvaluateNoticePeriod({
        changeType: d.changeType,
        publishedAtMs: nowMs,
        effectiveAtMs: reqEffectiveAtMs,
        hasExistingEffective,
        storedEffectiveAtMs: revSnap.exists ?
          srvLegalTimeMs(revSnap.data()?.effectiveAt) : null,
      });
      if (!notice.ok) {
        const hint = notice.earliestEffectiveAtMs != null ?
          ` earliest=${new Date(notice.earliestEffectiveAtMs).toISOString()}` :
          notice.storedEffectiveAtMs != null ?
            ` stored=${new Date(notice.storedEffectiveAtMs).toISOString()}` :
            "";
        throw new HttpsError("failed-precondition",
          `LEGAL_${notice.reason}${hint}`,
          {reason: notice.reason,
            earliestEffectiveAtMs: notice.earliestEffectiveAtMs ?? null,
            storedEffectiveAtMs: notice.storedEffectiveAtMs ?? null});
      }

      // [.55] SA 가 본 예정 판과 지금 예정 판이 다르면 조용히 덮지 않는다(두 SA 가 "예정 없음" 을 보고 동시에 발행한 경우 포함).
      //   발행본은 고쳐 쓰지 않으므로 (항목, 버전) 이 예정 판 전체를 가리킨다 — 버전 비교로 충분하다.
      //   보내지 않은 요청(구 SA 앱)은 비교하지 않는다. 지금 예정 판이 바로 이 발행본이면 단순 재전달이라 쓰기 없이 성공한다.
      if (Object.prototype.hasOwnProperty.call(d, "expectedUpcomingVersion")) {
        const upNow = at >= 0 && items[at].upcoming != null &&
          typeof items[at].upcoming === "object" ?
          items[at].upcoming as Record<string, unknown> : null;
        const curUp = upNow ? String(upNow.version ?? "") : "";
        const exp = typeof d.expectedUpcomingVersion === "string" ?
          d.expectedUpcomingVersion : "";
        if (curUp !== exp) {
          if (upNow && String(upNow.revisionId ?? "") === revisionId) {
            alreadyPublished = true;
            return;
          }
          throw new HttpsError("failed-precondition",
            "LEGAL_UPCOMING_STALE 다른 관리자가 시행 예정 약관을 바꿨습니다. 목록을 다시 불러와 확인해 주세요.",
            {reason: "UPCOMING_STALE", currentUpcomingVersion: curUp || null});
        }
      }

      const effectiveAt =
        admin.firestore.Timestamp.fromMillis(notice.effectiveAtMs);

      if (verdict.reason === "CREATE") {
        // create — 이미 있으면 실패한다. 발행본을 덮어쓰는 경로를 두지 않는다.
        //   `effectiveAt` 도 여기서 한 번만 정해진다. 나중에 바꿀 수 있으면
        //   고지기간 자체를 사후에 줄일 수 있다.
        tx.create(revRef, {
          itemId, version, title, content,
          contentHash: hash,
          isRequired: d.isRequired !== false,
          changeType: notice.changeType,
          effectiveAt,
          publishedAt: admin.firestore.FieldValue.serverTimestamp(),
          publishedBy: callerUid,
        });
      }

      const baseFields: Record<string, unknown> = {
        id: itemId,
        title,
        content,
        isRequired: d.isRequired !== false,
        isActive: d.isActive !== false,
        version,
        revisionId,
        contentHash: hash,
        effectiveAt,
        order: typeof d.order === "number" ? d.order :
          (at >= 0 ? items[at].order : items.length + 1),
        updatedAt: admin.firestore.Timestamp.now(),
      };

      // 어느 자리에 둘지는 순수 함수가 정한다 — writer 안에 인라인으로
      //   두면 실행으로 확인할 수 없다(`.5A` 변이 M12 가 그렇게 빠져나갔다).
      const placed = lpPlacePublishedRevision({
        items,
        itemId,
        revisionId,
        baseFields,
        upcomingFields: {
          version, revisionId, title, content,
          contentHash: hash, effectiveAt,
        },
        effectiveAtMs: notice.effectiveAtMs,
        nowMs,
      });
      if (!placed.ok) {
        throw new HttpsError("failed-precondition",
          "LEGAL_EFFECTIVE_AT_IN_PAST 이미 지난 시행일로는 현재 약관을 " +
          "바꿀 수 없습니다. 새 버전을 사전고지 기간과 함께 발행해 주세요.",
          {reason: placed.reason});
      }
      items = placed.items;

      tx.set(termsRef, {
        items,
        updatedAt: admin.firestore.FieldValue.serverTimestamp(),
        updatedBy: callerUid,
      }, {merge: true});
    });

    return {success: true, revisionId, contentHash: hash,
      effectiveAtMs: reqEffectiveAtMs, alreadyPublished};
  }
);

// ── callableGetEffectiveLegalTerms ───────────────────────
//
// [R7-PAYROLL-POLICY.5B] **어느 판이 시행 중인가**를 서버가 답한다.
//
//   `.5A` 가 발행과 시행을 분리하고 나서 남은 구멍이 이것이었다.
//
//     앱은 `app_settings/legal_terms` 를 직접 읽었다. 비로그인 가입 화면도
//     그 경로를 쓰므로 **서버 시각을 알 수 없고**, 그래서 base 를 그대로
//     현재 약관으로 썼다. base 는 정기 reconciliation 이 올려 주기 전까지
//     낡아 있을 수 있다.
//
//     그 결과 시행 정각부터 스케줄러 실행까지 앱은 옛 판 A 를 보여 주고,
//     서버는 B 를 요구한다. 사용자가 A 에 동의하면
//     `TERMS_VERSION_STALE` 로 거절되고, 가입 화면은 같은 payload 로
//     재시도를 반복한다 — 영원히 실패한다.
//
//   그래서 판정을 서버로 옮긴다. 이 함수가 돌려주는 것은
//   `srvResolveLegalProjection` 의 결과 그대로다 — readiness·동의 writer 와
//   **같은 해석기**이므로 세 표면이 어긋날 수 없다.
//
//   본문은 **발행본에서** 가져온다. projection 의 content 는 포인터가
//   가리키는 글의 사본일 뿐이고, 증거는 고쳐 쓸 수 없는 쪽에 있다. 공개
//   웹(`legal-reader.js`)도 같은 규칙을 쓰므로 앱과 웹이 같은 글을 본다.
//
//   ── 인증을 요구하지 않는 이유 ─────────────────────────────────
//   회원가입 중에는 계정이 없다. 그런데 가입하려면 **지금 시행 중인 약관**을
//   보고 동의해야 한다. 공개되는 것은 이미 `legal_revisions` 와
//   `app_settings/legal_terms` 에서 비인증으로 읽을 수 있는 법적 문서뿐이고,
//   사용자별 동의 이력은 여기서 돌려주지 않는다(그쪽은
//   `callableGetLegalReadiness` 가 인증을 요구한다).
//   App Check 는 그대로 강제한다.
export const callableGetEffectiveLegalTerms = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async () => {
    const termsSnap = await db.collection("app_settings")
      .doc("legal_terms").get();
    const nowMs = admin.firestore.Timestamp.now().toMillis();
    const resolved = srvResolveLegalProjection(termsSnap.data()?.items, nowMs);

    // 발행본을 한 번에 읽는다 — 항목마다 따로 읽지 않는다.
    const revIds = resolved.effective
      .map((i) => i.revisionId)
      .filter((x): x is string => typeof x === "string" && x !== "");
    const revs = new Map<string, Record<string, unknown>>();
    if (revIds.length > 0) {
      const snaps = await db.getAll(
        ...revIds.map((id) => db.collection("legal_revisions").doc(id)));
      for (const s of snaps) {
        if (s.exists) revs.set(s.id, s.data() as Record<string, unknown>);
      }
    }

    // 어느 글을 내보낼지는 순수 함수가 정한다 — 발행본과 사본 중 무엇을
    //   쓰는지가 실행으로 확인돼야 한다.
    const effectiveItems = resolved.effective.map((item, idx) =>
      lpComposeEffectiveLegalItem({
        item,
        raw: resolved.effectiveRaw[idx] ?? {},
        revision: item.revisionId ? revs.get(item.revisionId) : undefined,
      }));

    // [R7-PAYROLL-POLICY.5B.1] 필수 약관을 지금 동의받을 수 있는가.
    //   앱이 `verified` 를 읽지 않아 `verified:false` 인 필수 약관도 평범한
    //   약관으로 표시됐다. 판정을 서버가 내려 주고, 앱은 그것을 그린다 —
    //   화면이 자기 규칙으로 무결성을 판단하지 않는다.
    const integrity = lpEvaluateRequiredIntegrity(effectiveItems);

    return {
      effectiveItems,
      // 필수 약관 무결성 — ok:false 면 동의를 받을 수 없다.
      requiredIntegrity: {
        ok: integrity.ok,
        mismatchedItemIds: integrity.mismatched,
        emptyItemIds: integrity.empty,
      },
      // 안내용이다 — 동의를 받지 않는다.
      upcomingItems: resolved.upcoming.map((u) => ({
        itemId: u.itemId,
        version: u.version,
        revisionId: u.revisionId,
        effectiveAtMs: u.effectiveAtMs,
      })),
      serverNowMs: nowMs,
    };
  }
);

// ── callableGetLegalReadiness ────────────────────────────
//
// [R7-LEGAL.1B.1] 화면이 읽는 **유일한** 법적 준비 상태.
//
//   화면이 `user.version != terms.version` 같은 비교를 직접 하면 정책이
//   두 벌이 된다. 그래서 판정은 서버에만 두고 결과만 내려 준다.
//
//   실패는 throw 다. 호출자는 그것을 ERROR 로 그려야 하고, "동의하지
//   않았다" 로 그리면 안 된다.
export const callableGetLegalReadiness = onCall(
  {region: "asia-northeast3", enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const callerUid = requireAuth(request);
    return srvReadLegalReadiness(callerUid);
  }
);
// [L9 · 판정289] callableGetLegalReadiness 응답 모양 — 기존 endpoint 와 묶음이 같은 helper 를 쓴다(옮기기만).
async function srvReadLegalReadiness(
  uid: string, getUserSnap?: () => Promise<FirebaseFirestore.DocumentSnapshot>
) {
  const r = await srvLegalReadiness(uid, getUserSnap);
  return {
    status: r.status,
    reconsentRequired: r.reconsentRequired,
    legacyUnknown: r.legacyUnknown,
    optionalUnanswered: r.optionalUnanswered,
    // [R7-PAYROLL-POLICY.5A] 고지는 됐지만 아직 시행되지 않은 판.
    //   `status` 에 섞지 않는다 — 섞으면 "아직 효력 없는 약관에 동의하지
    //   않으면 앱 사용 불가" 가 된다. 안내만 할 수 있게 따로 내려 준다.
    upcoming: r.upcoming,
  };
}

// ── callableGiveApplicationDocumentConsent ──────────────────
// [R1.2] 기존 지원서에 대한 최신 서류 열람 동의.
//
//   v2 지원서를 v3로 조용히 올리지 않는다. 근로자가 새 문구를 보고 다시
//   동의해야 하고, 그 동의는 **그 지원서 하나**에만 적용된다.
//   지원서를 새로 내게 만들지는 않는다 — 좌석과 이력이 그대로 유지된다.
export const callableGiveApplicationDocumentConsent = onCall(
  {region: "asia-northeast3", enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const callerUid = requireAuth(request);
    const {applicationId, documentAccessConsentVersion, documentAccessConsentGiven} =
      request.data as {
        applicationId?: string; documentAccessConsentVersion?: string;
        documentAccessConsentGiven?: unknown;
      };
    if (!applicationId) {
      throw new HttpsError("invalid-argument", "applicationId가 필요합니다.");
    }
    // [CONSENT-R4b · C-R4-1] 이 endpoint 호출 자체를 동의로 보지 않는다 — 실제 given 이
    //   true 일 때만 받는다. false·결손·문자열은 읽기 전에 거절한다(쓰기 0 · 알림 0).
    //   클라이언트 동의 전용 창도 '동의하기' 뒤 given:true 를 보낸다(후보 my_applications_screen).
    if (documentAccessConsentGiven !== true) {
      throw new HttpsError("invalid-argument",
        "서류 열람에 동의해야 진행할 수 있습니다.", {code: "CONSENT_NOT_GIVEN"});
    }
    // [INVITE-PREACCEPT] 허용 버전은 상태에 따라 하나다(아래 tx 안에서 다시 본다).
    // [CONSENT-R4] 여기서는 새 세대 두 판본 중 하나인지만 — 은퇴·모르는·없는 판본은
    //   읽기 전에 정확한 code 로 거절한다(쓰기 0).
    {
      const pre = srvConsentVersionReject(documentAccessConsentVersion, null);
      if (pre) throw new HttpsError(pre.httpCode, pre.message, {code: pre.code});
    }
    const ref = db.collection("applications").doc(applicationId);
    let alreadyConsented = false;
    await db.runTransaction(async (tx) => {
      alreadyConsented = false;
      const fresh = await tx.get(ref);
      if (!fresh.exists) throw new HttpsError("not-found", "지원서를 찾을 수 없습니다.");
      if (fresh.get("uid") !== callerUid) {
        throw new HttpsError("permission-denied", "본인의 지원서만 처리할 수 있습니다.");
      }
      const st = (fresh.get("status") as string | undefined) ?? "";
      // 이미 끝난 관계에 동의를 덧붙이지 않는다.
      if (!APPLICANT_REVIEW_STATUSES.includes(st) &&
          !CONFIRMED_STATUSES.includes(st)) {
        throw new HttpsError("failed-precondition", "처리할 수 없는 지원 상태입니다.");
      }
      // [INVITE-PREACCEPT] 초대에 대한 사전 동의는 **수락 가능 기간 안에서만**.
      //   기한이 지난(스케줄러가 아직 EXPIRED 로 바꾸지 않은) 초대에 동의를
      //   받으면, 관리자가 끝난 초대로 서류를 열람하는 창이 생긴다.
      //   slot 을 트랜잭션 안에서 읽어 수락 guard 와 같은 식으로 본다.
      // [INVITE-PREACCEPT] 한 화면 = 한 문장 = 한 버전. 초대 화면은 초대 문구만
      //   보여주므로 초대 판본만, 그 밖(직접 지원·확정 후 재동의)은 일반 판본만 받는다.
      //   다른 버전이 오면 사용자가 본 문장과 기록이 어긋난다.
      // [CONSENT-R4] 새 세대: 초대 = invite-v2, 그 밖 = v4.
      const expectedVersion = st === "INVITED" ?
        DOCUMENT_ACCESS_CONSENT_INVITE_V2 : DOCUMENT_ACCESS_CONSENT_V4;
      {
        const mis = srvConsentVersionReject(documentAccessConsentVersion, expectedVersion);
        if (mis) throw new HttpsError(mis.httpCode, mis.message, {code: mis.code});
      }
      if (st === "INVITED") {
        const block = await srvInviteConsentWindowBlockTx(
          tx, fresh.data()!, Date.now());
        if (block) throw new HttpsError("failed-precondition", block);
      }
      // [INVITE-PREACCEPT] 중복 요청은 쓰지 않는다 — 처음 동의 시각을 보존한다.
      //   상태·집계·계약은 이 writer 가 원래 건드리지 않는다.
      // [CONSENT-R4b · C-R4-2] '이미 동의'= 같은 세대 판본 + Given true + At 이 유효하고 미래가 아님.
      //   (초대 수락 보존과 같은 함수.) At 결손·형식오류·미래면 이번 판본으로 새로 기록한다.
      //   덮어쓰는 기존 값(출처·parent 포함, 형식 맞는 값만)은 이력 한 줄에 남기고,
      //   새 명시 동의이므로 낡은 승계 표시(inheritedFrom)는 canonical 에서 지운다.
      const freshData = fresh.data() ?? {};
      const nowTs = admin.firestore.Timestamp.now();
      if (srvConsentValidSameGeneration(freshData, nowTs.toMillis()).valid) {
        alreadyConsented = true;
        return;
      }
      const now = nowTs;
      tx.update(ref, {
        documentAccessConsentGiven: true,
        documentAccessConsentAt: now,
        documentAccessConsentVersion: expectedVersion,
        documentAccessConsentSource: "CONSENT_ONLY",
        ...(freshData["documentAccessConsentInheritedFrom"] !== undefined ?
          {documentAccessConsentInheritedFrom: admin.firestore.FieldValue.delete()} : {}),
        idCardConsentGiven: true,
        idCardConsentAt: now,
        statusHistory: admin.firestore.FieldValue.arrayUnion({
          status: st, at: now, by: callerUid,
          action: "DOCUMENT_ACCESS_CONSENT_UPDATED",
          reason: expectedVersion,
          ...srvPrevConsentEvidence(freshData),
        }),
      });
    });
    return {success: true, alreadyConsented};
  }
);

/**
 * [INVITE-PREACCEPT] 초대 사전 동의를 받아도 되는가 — 트랜잭션 안에서 판정.
 *
 *   `srvInviteWindowClosed`(저장된 만료·snapshot 근무 시작) 위에, 수락
 *   guard 와 **같은 리졸버**로 slot 의 canonical 근무 시작을 다시 본다.
 *   시작시각을 확인하지 못하면 받지 않는다(fail-closed).
 *
 * @param {FirebaseFirestore.Transaction} tx 트랜잭션
 * @param {FirebaseFirestore.DocumentData} appData 초대 지원서
 * @param {number} nowMs 판정 시각
 * @return {Promise<string|null>} 거절 사유, 받아도 되면 null
 */
async function srvInviteConsentWindowBlockTx(
  tx: FirebaseFirestore.Transaction,
  appData: FirebaseFirestore.DocumentData,
  nowMs: number
): Promise<string | null> {
  let slotExists = false;
  let slotData: Record<string, unknown> | undefined;
  const toId = appData["toId"] as string | undefined;
  const slotId = appData["slotId"] as string | undefined;
  // [INVITE-LIFECYCLE] 공고도 같은 트랜잭션에서 읽는다 — 수락 tx 와 같은 판정.
  const toSnap = toId ? await tx.get(db.collection("tos").doc(toId)) : null;
  if (!srvIsLongTermInvite(appData) && toId && slotId) {
    const s = await tx.get(
      db.collection("tos").doc(toId).collection("slots").doc(slotId));
    slotExists = s.exists;
    if (s.exists) slotData = s.data();
  }
  return srvInviteConsentWindowBlock(appData, slotExists, slotData, nowMs, {
    toData: toSnap?.exists ? toSnap.data() : undefined,
  });
}

/**
 * [INVITE-PREACCEPT] 위 판정의 순수 부분 — 읽기 없이 테스트할 수 있게 분리.
 *
 * @param {FirebaseFirestore.DocumentData} appData 초대 지원서
 * @param {boolean} slotExists 슬롯 존재 여부
 * @param {Record<string, unknown>|undefined} slotData 슬롯 데이터
 * @param {number} nowMs 판정 시각
 * @return {string|null} 거절 사유, 받아도 되면 null
 */
function srvInviteConsentWindowBlock(
  appData: FirebaseFirestore.DocumentData,
  slotExists: boolean,
  slotData: Record<string, unknown> | undefined,
  nowMs: number,
  // [INVITE-LIFECYCLE] 공고를 읽은 호출자는 넘긴다 — 모집 종료(수동 마감·
  //   삭제 등)를 수락과 같은 함수로 본다. 생략하면(옛 호출) 판정하지 않는다.
  closure?: {toData: Record<string, unknown> | undefined}
): string | null {
  if (srvInviteWindowClosed(appData, nowMs)) {
    return "초대 수락 기한이 지나 동의할 수 없습니다.";
  }
  if (closure) {
    const ended = srvInviteRecruitClosureBlock(
      closure.toData,
      srvIsLongTermInvite(appData) ? undefined : (slotExists ? slotData : undefined),
      appData["wdId"] as string | undefined);
    if (ended) return ended;
  }
  if (srvIsLongTermInvite(appData)) return null;
  const resolved = srvResolveGuardShiftStart(appData, slotExists, slotData);
  if (!resolved.ok) {
    return "근무 일정을 확인할 수 없어 동의할 수 없습니다. 담당자에게 문의해 주세요.";
  }
  if (nowMs >= resolved.startMs) {
    return "근무가 이미 시작되어 동의할 수 없습니다.";
  }
  return null;
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  srvReadLegalReadiness,
};
