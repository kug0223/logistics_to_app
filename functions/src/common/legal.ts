// common/legal.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import * as admin from "firebase-admin";
import {
  legalRevisionId as lpRevisionId,
  resolveProjectionItems as lpResolveProjectionItems,
  type ProjectionItem as LpProjectionItem,
} from "../legal_publication";
import {
  evaluateLegalReadiness as lrEvaluate,
  type LegalReadiness as LrLegalReadiness,
} from "../legal_readiness";
import {db} from "./firebase";
import {srvLegalTimeMs} from "./kst";

/** [R7-PAYROLL-POLICY.5A] 지금 시행 중인 항목과, 아직 시행 전인 예정 항목. */
type SrvLegalProjection = {
  /** 지금 **시행 중인** 활성 항목. 모든 판정의 기준이다. */
  effective: LpProjectionItem[];
  /**
   * [R7-PAYROLL-POLICY.5B] 시행 중인 항목의 **저장된 자리들**.
   *
   *   순서가 `effective` 와 같다. 제목·본문·순서는 판정에 쓰이지 않지만
   *   화면에 보여 줘야 하고, 그것을 또 다른 곳에서 다시 해석하면 "어느 판이
   *   시행 중인가" 의 답이 두 벌이 된다. 그래서 같은 해석에서 함께 꺼낸다.
   *
   *   승격이 적용된 경우 `upcoming` 쪽 제목·본문이 들어 있다.
   */
  effectiveRaw: Array<Record<string, unknown>>;
  /** 고지는 됐지만 아직 시행되지 않은 것. 판정 기준이 **아니다**. */
  upcoming: Array<{itemId: string; version: string; revisionId: string;
    effectiveAtMs: number}>;
};

/**
 * [R7-PAYROLL-POLICY.5A] projection 을 **서버 시각 기준**으로 해석한다.
 *
 *   `.5A` 이전에는 projection 항목이 곧 현재 약관이었다. 발행하는 순간
 *   교체됐으므로 사전고지 기간을 표현할 자리가 없었다.
 *
 *   이제 base 는 시행 중인 판이고 `upcoming` 은 예정 판이다. 시행 시각이
 *   지난 예정 판은 정기 reconciliation 이 base 로 올리지만, 그 사이에도
 *   판정이 틀리면 안 되므로 읽는 쪽에서 한 번 더 해석한다.
 *
 *   `nowMs` 는 반드시 서버 시각이다 — 기기 시계를 쓰면 시계를 돌린
 *   사용자에게 아직 시행되지 않은 약관이 적용된다.
 *
 * @param {unknown} rawItems `app_settings/legal_terms.items`
 * @param {number} nowMs 서버 기준 현재 시각
 * @return {SrvLegalProjection} 시행 중인 것과 예정된 것
 */
function srvResolveLegalProjection(
  rawItems: unknown,
  nowMs: number,
): SrvLegalProjection {
  // [R7-PAYROLL-POLICY.5B] 해석 자체는 순수 모듈에 있다. 예전에는 이 함수
  //   안에 있었고, 그래서 시각 변환·예정 판 유효성·어느 쪽 본문을 쓸지가
  //   실행으로 확인되지 않았다(변이 B7·B8 이 그 자리로 빠져나갔다).
  //   여기 남는 것은 **저장된 시각을 읽는 방법**을 넘겨 주는 일뿐이다.
  return lpResolveProjectionItems({rawItems, nowMs, toMs: srvLegalTimeMs});
}

/**
 * [R7-LEGAL.1B.1] 법적 준비 상태를 한 곳에서 읽는다.
 *
 *   화면도, 다른 callable 도 스스로 버전을 비교하지 않는다 — 비교 규칙이
 *   여러 곳에 생기면 각자 다른 답을 말하게 된다.
 *
 *   조회에 실패하면 **throw 한다.** 모르는 것을 "미동의" 로 바꾸지 않기
 *   위해서다(ERROR ≠ RECONSENT_REQUIRED). 호출자가 그 구분을 한다.
 *
 *   [R7-PAYROLL-POLICY.5A] 기준은 **시행 중인 판**이다. 고지만 된 예정
 *   판으로 재동의를 요구하면, 아직 효력도 없는 약관에 동의하지 않으면
 *   앱을 못 쓰게 된다. 예정 판은 `upcoming` 으로 따로 알린다.
 *
 * @param {string} uid 대상 사용자
 * @return {Promise<object>} 판정과 시행 예정 안내
 */
async function srvLegalReadiness(
  uid: string,
  getUserSnap?: () => Promise<FirebaseFirestore.DocumentSnapshot>,
): Promise<LrLegalReadiness & {upcoming: SrvLegalProjection["upcoming"]}> {
  // [L9 · 판정289] users 는 요청 단위 공유 getter 가 있으면 그것을 쓴다(invocation 간 캐시 0).
  const [termsSnap, userSnap] = await Promise.all([
    db.collection("app_settings").doc("legal_terms").get(),
    getUserSnap ? getUserSnap() : db.collection("users").doc(uid).get(),
  ]);

  const nowMs = admin.firestore.Timestamp.now().toMillis();
  const resolved = srvResolveLegalProjection(termsSnap.data()?.items, nowMs);
  const activeItems = resolved.effective;

  // 발행본이 실재하는지 본다 — "새 판" 과 "옛 기록" 을 가르는 기준이다.
  const wanted = activeItems.map((i) =>
    i.revisionId ?? lpRevisionId(i.id, i.version));
  const published = new Set<string>();
  if (wanted.length > 0) {
    const refs = wanted.map((id) => db.collection("legal_revisions").doc(id));
    const snaps = await db.getAll(...refs);
    for (const s of snaps) if (s.exists) published.add(s.id);
  }

  return {
    ...lrEvaluate({
      activeItems,
      consent: (userSnap.data()?.termsConsent ?? {}) as Record<string, {
        agreed?: unknown; version?: unknown; revisionId?: unknown;
      }>,
      publishedRevisionIds: published,
    }),
    upcoming: resolved.upcoming,
  };
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  srvResolveLegalProjection,
  srvLegalReadiness,
};
