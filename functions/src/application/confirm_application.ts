// application/confirm_application.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-04 S2-분할 · application/confirm.ts 에서 나눔).
import {HttpsError} from "firebase-functions/v2/https";
import {Timestamp} from "firebase-admin/firestore";
import * as admin from "firebase-admin";
import {contractPeriodEndMs, CONTRACT_PERIOD_RULE_VERSION} from "../contract_period";
import {
  srvAssertAppPromiseMinWageInTx52,
  srvBuildMatchingProvenance,
  srvProbeLegacyIdCardObject,
  srvResolveMatchingReadiness,
  srvWithLegacyIdCardObject,
} from "./shared";
import {srvApplySeatCommitOverlap, srvCollectSeatCommitOverlap} from "../common/application";
import {
  srvAssertCommitmentContractReadyInTx,
  srvAssertCommitmentSeatOpen,
  srvCommitmentPolicySnapshotFields,
} from "./commitment_gates";
import {
  onCall,
  srvAssertAccountNotFrozenInTx,
  srvAssertNoRestrictionForNewCommitment,
} from "../common/callable";
import {BIZ_DOC_REVIEW_COL, srvBizReviewId} from "../common/documents";
import {db} from "../common/firebase";
import {CONFIRMABLE_APPLICATION_STATUSES, CONFIRM_FINALIZE_PENDING_FIELD} from "../common/statuses";
import {NOTIF_JOB_COL, srvNotificationJobDoc} from "../common/notify";
import {srvKstDayStartMs} from "../common/kst";
import {getWorkDetailCount} from "../common/to_counters";
import {authorizeBusiness, requireAuth} from "../common/guard";
import {srvReassertMatchingReadinessInTx, srvCapacityTargetWds} from "./confirm";

// ── callableConfirmApplication ───────────────────────────────
// 지원서 확정 (PENDING → CONTRACT_PENDING) — 서버 사이드 원자적 처리
// [MED-3 해결] workTypeConfirmedCounts 위조 완전 차단 — 클라이언트 트랜잭션 제거
// Input : { applicationId, message? }
// Output: { success, alreadyConfirmed, capacityWarning?, workEndDate?, workDays? }
export const callableConfirmApplication = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    const {applicationId, message, businessId: claimedBusinessId} =
      request.data as {
        applicationId: string; message?: string; businessId?: string;
      };
    if (!applicationId || typeof applicationId !== "string") {
      throw new HttpsError("invalid-argument", "applicationId가 필요합니다.");
    }
    // [L2-FIX] 확정 메시지 길이 제한
    if (message !== undefined && (typeof message !== "string" || message.length > 500)) {
      throw new HttpsError("invalid-argument", "메시지는 500자 이내로 입력해주세요.");
    }

    // [CROSS-DOMAIN-R5.1D] 인가를 지원서를 읽기 **전에** 끝낸다.
    //
    //   businessId를 문서에서만 얻으면 인가 전에 문서를 읽을 수밖에 없고,
    //   그러면 없는 id와 있는 id의 응답이 갈려 존재 확인 수단이 된다.
    //   호출자가 어느 사업장 일인지 먼저 말하게 하고, 그 사업장에 대한
    //   권한을 먼저 본다. 권한이 없으면 어떤 id에 대해서도 같은 답이다.
    //   이후 문서의 businessId가 주장과 다르면 없는 것과 같이 답한다 —
    //   남의 사업장 지원서를 자기 사업장 이름으로 물어볼 수 없다.
    //
    //   선택 인자로 두면 생략한 직접 호출이 옛 순서로 떨어져 구멍이 그대로
    //   남는다(실측: 같은 사업장 P0가 403/404로 존재를 구분). 그래서 필수다.
    if (typeof claimedBusinessId !== "string" || claimedBusinessId.length === 0) {
      throw new HttpsError("invalid-argument", "businessId가 필요합니다.");
    }
    // [SUBADMIN-PERM-01] 서브어드민 canManageTo 세부 권한 검증 — [L57] 아래 두 번째 판정과 합쳐 이 한 곳에서 한다(공용 장치 authorizeBusiness).
    await authorizeBusiness(callerUid, claimedBusinessId, {perm: "canManageTo"});

    const appRef = db.collection("applications").doc(applicationId);
    const appSnap = await appRef.get();
    if (!appSnap.exists) throw new HttpsError("not-found", "지원서를 찾을 수 없습니다.");
    const appDataPre = appSnap.data()!;
    const businessId = appDataPre.businessId as string;

    // [CROSS-DOMAIN-R5.1D] 주장한 사업장과 실제 소속이 다르면 없는 것과 같다.
    if (businessId !== claimedBusinessId) {
      throw new HttpsError("not-found", "지원서를 찾을 수 없습니다.");
    }

    // [SEC-ROLE] 사업장 관리자 권한 검증
    // [CROSS-DOMAIN-R5.1C] 사업장과 무관한 호출자에게는 존재 여부를 알리지 않는다.
    //
    //   businessId는 지원서 문서에서만 얻어지므로(클라이언트 전달값을 믿지
    //   않는다) 문서를 먼저 읽을 수밖에 없다. 그 상태로 소속 실패를 그대로
    //   내보내면 없는 id는 404, 있는 id는 403이 되어 남의 사업장 지원서
    //   존재 여부를 확인하는 수단이 된다.
    //   소속이 없으면 없는 id와 **같은** 응답으로 돌려준다.
    //
    //   반면 그 사업장의 member인데 canManageTo가 없는 경우는 아래에서
    //   그대로 permission-denied다 — 이미 그 사업장 지원서의 존재를 아는
    //   사람이고, 여기서 not-found로 바꾸면 권한 없음을 없는 것처럼 말하게 된다.
    // [L57 · 판정291 B7] 두 번째 assertBizAdmin + member 읽기를 없앴다.
    //   위 [CROSS-DOMAIN-R5.1D] 블록이 **같은 caller · 같은 사업장**(businessId === claimedBusinessId 를 방금 확인)에
    //   대해 같은 판정(SUPER_ADMIN/admin/owner 또는 member.canManageTo)을 지원서 읽기 **전에** 이미 끝냈다.
    //   소속 없는 호출자는 그 블록에서 id 와 무관하게 같은 permission-denied 를 받으므로 존재 masking 도 그대로다.

    // [CONFLICT-OF-INTEREST] 본인 지원서 직접 확정 차단 (서브어드민·관리자 모두 해당)
    const applicantUid = appDataPre.uid as string | undefined;
    if (applicantUid && applicantUid === callerUid) {
      throw new HttpsError(
        "permission-denied",
        "본인의 지원서는 직접 확정할 수 없습니다."
      );
    }
    // uid 없는 지원서는 schedule lock 구성 불가 — 사전 차단
    if (!applicantUid) throw new HttpsError("invalid-argument", "지원서에 uid 정보가 없습니다.");

    // [DOCUMENT-VERIFICATION-INTEGRITY-R1.2] 서류 검토가 확정의 전제다.
    //
    //   경고만 띄우고 확정을 허용하면 "미검토 확정 → 근무 → 급여 → 그때 처음
    //   서류 확인"이라는 중복 업무가 그대로 남는다. 이 제품의 목표는 지원
    //   검토 한 번으로 급여 준비까지 끝내는 것이므로 hard gate로 둔다.
    //
    //   확정하는 사람이 서류를 본 사람일 필요는 없다(PART R). 검사하는 것은
    //   호출자의 권한이 아니라 **이 사업장의 현재 검토가 유효한가**이다.
    //   관리자 A(canManageWage 보유)가 확인하고 서브관리자 B(canManageTo만)가
    //   확정하는 흐름이 정상이다.
    //
    //   이미 CONTRACT_PENDING인 재시도 경로는 이 검사를 다시 하지 않는다 —
    //   좌석은 이미 잡혔고, 여기서 막으면 복구가 불가능해진다.
    let confirmReviewProvenance: Record<string, unknown> | null = null;
    const confirmReviewGate = async (): Promise<void> => {
      const [workerSnap, reviewSnap] = await Promise.all([
        db.collection("users").doc(applicantUid).get(),
        db.collection(BIZ_DOC_REVIEW_COL)
          .doc(srvBizReviewId(businessId, applicantUid)).get(),
      ]);
      // [PII-DOC-R1.5] 확정은 **근무에 대한 약속**이다 — 급여계좌 상태는
      //   이 질문의 일부가 아니다. 통장사본이 없거나 불일치여도 근무 확정은
      //   막지 않고, 급여 준비는 R1.6의 Payroll Readiness가 따로 판단한다.
      //
      //   그리고 정상 사용자는 사람 검토 없이 통과한다 — 자동 정합성이
      //   현재 문서에 대해 MATCHED면 그것으로 충분하다. 사람 검토는
      //   자동 판정이 안 되는 경우의 fallback으로 남는다.
      // [DOC-LATE-DELETE.7 · B3] 상태 필드 없는 예전 문서는 지금 객체를 직접 본다.
      const confirmLegacy =
        await srvProbeLegacyIdCardObject(workerSnap.data(), applicantUid);
      const readiness = srvResolveMatchingReadiness(
        srvWithLegacyIdCardObject(workerSnap.data(), confirmLegacy), reviewSnap.data());
      if (!readiness.ready) {
        throw new HttpsError(
          "failed-precondition",
          readiness.reason ?? "지원자 신분증 확인이 필요합니다.");
      }
      // [AUDIT-X11] 어떤 서류·계좌를 본 뒤 확정했는지 재구성 가능해야 한다.
      //   [R1.5] 통과 근거(자동/사람)도 함께 남긴다 — 나중에 "왜 통과됐나"를
      //   물었을 때 답할 수 있어야 한다.
      // [INVITE-PARITY] 초대 수락과 같은 함수로 만든다 — 자동/사람 근거 분리.
      confirmReviewProvenance = srvBuildMatchingProvenance(
        businessId, workerSnap.data(), reviewSnap.data(), readiness);
    };
    if ((appDataPre.status as string | undefined) === "PENDING") {
      await confirmReviewGate();
    }

    let alreadyConfirmed = false;
    // [6.1A] batch2 실패 후 CONTRACT_PENDING 상태에서 재호출 시 batch2 재시도 경로
    let isContractPendingRetry = false;
    // 트랜잭션 내 자동취소된 PENDING 정보 (응답 반환 + 클라이언트 알림용)
    let txAutoCanceledDetails: Array<{
      id: string; uid: string; businessName: string; businessId: string;
      selectedWorkType: string; workDateMs: number | null; toId: string;
    }> = [];

    // ── 1. 트랜잭션: 상태 체크 + SCHEDULE-CONFLICT-GUARD + CAPACITY-GUARD + CONTRACT_PENDING 선점 ──
    // 설계 원칙:
    //   - confirmation_locks/{uid} 문서를 트랜잭션에 포함해 같은 uid 동시 확정을 직렬화
    //   - tx.get(query)로 기존 CONFIRMED/CONTRACT_PENDING을 트랜잭션 읽기 집합에 포함
    //     → 읽기 후 다른 트랜잭션이 commit하면 이 트랜잭션은 재시도 → 재시도 시 최신 상태 재확인
    //   - 모든 읽기를 쓰기보다 먼저 수행 (Firestore 트랜잭션 제약)
    await db.runTransaction(async (tx) => {
      // ── PHASE 1: 모든 읽기 ──

      // R1. Application 상태 재확인
      const fresh = await tx.get(appRef);
      if (!fresh.exists) throw new HttpsError("not-found", "지원서를 찾을 수 없습니다.");
      const fd = fresh.data()!;
      const status = fd.status as string;

      if (status === "CONFIRMED") {
        alreadyConfirmed = true;
        return;
      }
      if (status === "CONTRACT_PENDING") {
        // [6.1A] batch2 실패 후 재호출 — 트랜잭션(W1~W4)은 이미 커밋됨, batch2 재시도 경로.
        // [12-06] 단, 이 함수의 확정이 batch2 를 아직 못 끝낸 경우(표지 있음)만. 표지가 없으면 이미 끝난 확정이거나
        //   다른 경로(승인·초대 수락·재배치)의 계약 대기 — 다시 쓰지 않고 멱등 성공(예전: batch2 재실행 · 실패 시 PENDING 으로 되돌림).
        if (fd[CONFIRM_FINALIZE_PENDING_FIELD] === true) {
          isContractPendingRetry = true;
        } else {
          alreadyConfirmed = true;
        }
        return; // 트랜잭션 쓰기 없이 종료
      }
      if (status === "CANCELED") throw new HttpsError("failed-precondition", "취소된 지원서는 확정할 수 없습니다.");
      if (status === "AUTO_CANCELED") throw new HttpsError("failed-precondition", "자동 취소된 지원서는 확정할 수 없습니다.");
      if (status === "REJECTED") throw new HttpsError("failed-precondition", "거절된 지원서는 확정할 수 없습니다.");
      // [12-06] 허용 목록 — 초대(INVITED)는 근로자 수락으로만 · 만료(EXPIRED) 등은 확정하지 않는다(승인 검토와 같은 목록).
      if (!CONFIRMABLE_APPLICATION_STATUSES.includes(status)) {
        throw new HttpsError("failed-precondition",
          status === "INVITED" ? "초대는 근로자가 수락해야 확정됩니다." : "대기 중인 지원서만 확정할 수 있습니다.",
          {code: "APPLICATION_NOT_CONFIRMABLE", status});
      }
      // [MW-52] 확정은 새 약속이다 — 지원 때 통과했어도 근무일 연도 기준으로 다시 본다(이미 CONFIRMED·CONTRACT_PENDING 재호출은 위에서 돌아갔다).
      //   [SERVER-MERGE-1] DEV .75 CONFIRM(aea2677f) 호출 자리.
      await srvAssertAppPromiseMinWageInTx52(tx, fd, "CONFIRM");

      // R1-B. [R7-P4.4E.11C.0C.0b §7·§8·§10] **대상 근로자**의 계정 freeze.
      //
      //   확정은 약속이다. 그런데 이 함수에는 대상 근로자의 계정 lifecycle
      //   검사가 **아예 없었다** — 서류 검토 gate 는 문서 버전만 본다.
      //   호출자(관리자)가 active 라는 사실은 근로자가 탈퇴 중이 아니라는
      //   뜻이 아니다(caller != target).
      //
      //   그리고 이 read 는 좌석/카운터 쓰기와 **같은 transaction** 에 있다.
      //   freeze 가 먼저 commit 되면 재시도에서 관측되어 거부되고, 이
      //   transaction 이 먼저 commit 되면 삭제 쪽이 그 약속을 발견한다
      //   (`.0a.6.2` 의 확정 약속 blocker).
      //
      //   위 두 early-return(이미 CONFIRMED · CONTRACT_PENDING 재시도)
      //   **뒤**에 둔다. 그 경로는 쓰기가 없고, 이미 성립한 약속의 후속
      //   처리이므로 freeze 로 막을 대상이 아니다(§14).
      // [RESTRICTION-COMMITMENT-GUARD · SERVER-MERGE-1] 같은 거래에서 읽은 근로자 문서로 노쇼 제재 중 새 약속을 막는다(DEV 10-21 00086 이후).
      srvAssertNoRestrictionForNewCommitment(await srvAssertAccountNotFrozenInTx(tx, applicantUid, "근로자"), "admin");
      // [GATE-IN-TX] 밖에서 본 신분증 문턱을 이 트랜잭션 안에서 다시 본다 — 근거도 여기서 본 문서로 남긴다.
      confirmReviewProvenance =
        await srvReassertMatchingReadinessInTx(tx, businessId, applicantUid);

      // [P4.4C.2A] 새 약속을 만들기 전에 **계약을 끝까지 만들 수 있는지** 본다.
      //
      //   확정 = 약속이다. 계약서 템플릿이나 사업주 날인이 없는 상태에서
      //   약속을 만들면, 근로자는 확정 통보를 받은 뒤 계약 단계에서 막힌다 —
      //   확정 이후에 계약 준비를 다시 요구하지 않는다는 정책 위반이다.
      //
      //   **transaction 안에서** 본다. 확인과 commit 사이에 템플릿·날인이
      //   지워지면 read-set 때문에 transaction 이 재시도된다.
      //   이미 CONFIRMED/CONTRACT_PENDING 인 약속은 건드리지 않는다 —
      //   readiness 상실로 기존 약속을 취소하거나 풀지 않는다.
      const cfmBizRef = db.collection("businesses").doc(businessId);
      const cfmBizSnap = await tx.get(cfmBizRef);
      // [H-M3] 계약 준비 + 급여 기준 확인 — 승인 입구와 같은 공통 관문(commitment_gates.ts).
      await srvAssertCommitmentContractReadyInTx(tx, businessId, cfmBizSnap.data(), fd, "확정");

      // [R7-PAYROLL-POLICY.4] 확정 = 약속이다. 그 약속의 **급여 계산 기준**이
      //   사업장이 확인하지 않은 값이면 약속을 만들지 않는다.
      //
      //   첫 공고 gate 만으로는 부족하다 — 이미 열려 있는 공고와 대기 중인
      //   지원서가 있기 때문이다(이 배포 시점에 반드시 있다). 그래서 새
      //   약속을 만드는 canonical writer 가 직접 본다. 같은 transaction 의
      //   read-set 에 사업장 문서가 있으므로 확인과 commit 사이에 정책이
      //   바뀌면 재시도된다.
      //
      //   이미 CONFIRMED/CONTRACT_PENDING 인 약속은 위에서 early-return 하므로
      //   **기존 근무의 출퇴근·계약·급여는 이 gate 에 걸리지 않는다.**
      //
      // [R7-PAYROLL-POLICY.4A] 보는 것은 사업장의 **현재** 기준이 아니라
      //   **이 지원서에 고정된 기준**이 확인됐는가다. 기존 열린 공고에서
      //   미확인 기준으로 지원이 들어왔고 그 뒤 사업장이 다른 기준을
      //   확인했다면, 그 확인은 이 약속의 확인이 아니다.
      //   지원서를 덮지도, 다른 기준의 확인을 빌려 쓰지도 않는다.
      //   (판정 = srvAssertCommitmentContractReadyInTx 안의 srvApplicationPolicyOwnership · 위에서 함께 본다)

      // R2. 직렬화 lock 문서 읽기 (같은 uid에 대한 동시 확정 트랜잭션 serialization)
      //     이 문서를 트랜잭션 읽기 집합에 포함하면 동일 uid 두 트랜잭션이 contention 발생
      //     → Firestore가 직렬화 → 두 번째 트랜잭션은 재시도 시 갱신된 상태로 재확인
      const lockRef = db.collection("confirmation_locks").doc(applicantUid);
      await tx.get(lockRef);

      // R3+R4. [R2.1] Seat Commit 겹침 계약 — 세 writer가 공유하는 한 벌.
      //   겹치는 CONFIRMED/CONTRACT_PENDING이 있으면 여기서 throw하고,
      //   겹치는 PENDING/INVITED를 모아 둔다. 쓰기는 W2에서 한다.
      const overlapPlan = await srvCollectSeatCommitOverlap(tx, {
        applicantUid,
        applicationId,
        fd,
      });

      // R5. TO/Slot 읽기 — CAPACITY-GUARD
      const toIdFresh = fd.toId as string | undefined;
      const slotIdFresh = fd.slotId as string | undefined;
      const selectedWorkType = fd.selectedWorkType as string | undefined;
      let slotRef: admin.firestore.DocumentReference | null = null;
      let slotFresh: admin.firestore.DocumentSnapshot | null = null;
      let toRef: admin.firestore.DocumentReference | null = null;
      let toFresh: admin.firestore.DocumentSnapshot | null = null;
      if (toIdFresh && selectedWorkType) {
        if (slotIdFresh) {
          slotRef = db.collection("tos").doc(toIdFresh).collection("slots").doc(slotIdFresh);
          slotFresh = await tx.get(slotRef);
        } else {
          toRef = db.collection("tos").doc(toIdFresh);
          toFresh = await tx.get(toRef);
        }
      }

      // ── PHASE 2: 검증 및 자동취소 대상 수집 ──

      // V1~V3. [R2.1] 겹침 판정·수집은 srvCollectSeatCommitOverlap이 이미 했다.
      //   여기서 다시 계산하지 않는다 — 규칙이 두 벌이 되면 다시 갈라진다.

      // [4J.0B] V3.5. [TO-STATUS-GATE] 수동마감 외 CLOSED/EXPIRED TO 확정 불가
      // - isManualClosed=true: 허용 (4I 설계 — 수동마감 후에도 기존 PENDING 관리 가능)
      // - TIME_EXPIRED(근무 시점 지남) / POSTING_EXPIRED(게시 만료): 차단
      // - FULL TO: 아래 CAPACITY-GUARD에서 별도 차단
      // [SLOT-001] 마감된 슬롯 확정 불가도 같은 공통 관문에서 본다(승인 입구와 한 벌).
      srvAssertCommitmentSeatOpen(toFresh, slotFresh, "확정");

      // V4. [CAPACITY-GUARD] 정원 서버 검증
      if (toIdFresh && selectedWorkType) {
        if (slotIdFresh && slotFresh?.exists) {
          // [SLOT-001] 마감된 슬롯에는 확정 불가
          const rawWDs = (slotFresh.data()!.workDetails as Record<string, unknown>[] | undefined) ?? [];
          for (const wd of srvCapacityTargetWds(fd, rawWDs, selectedWorkType, true)) {
            if (wd.workType === selectedWorkType) {
              const req = (wd.requiredCount as number | undefined) ?? 0;
              // [Phase 8.1E.5] getWorkDetailCount() 사용 — workTypeCounts 제거
              const {confirmedCount: conf} = getWorkDetailCount(slotFresh.data()!, wd as Record<string, unknown>);
              if (req > 0 && conf >= req) {
                throw new HttpsError("failed-precondition", `정원이 초과되었습니다. (필요: ${req}명, 현재: ${conf}명 확정)`);
              }
              break;
            }
          }
        } else if (toFresh?.exists) {
          const confCounts = toFresh.data()!.workTypeConfirmedCounts as Record<string, number> | undefined;
          const conf = (confCounts?.[selectedWorkType]) ?? 0;
          const rawWDs = (toFresh.data()!.workDetails as Record<string, unknown>[] | undefined) ?? [];
          for (const wd of rawWDs) {
            if (wd.workType === selectedWorkType) {
              const req = (wd.requiredCount as number | undefined) ?? 0;
              if (req > 0 && conf >= req) {
                throw new HttpsError("failed-precondition", `정원이 초과되었습니다. (필요: ${req}명, 현재: ${conf}명 확정)`);
              }
              break;
            }
          }
        }
      }

      // ── PHASE 3: 모든 쓰기 (읽기 완료 후) ──
      const nowTs = admin.firestore.Timestamp.now();

      // W1. Lock 문서 갱신 — 다음 동시 확정 트랜잭션의 재시도 트리거
      tx.set(lockRef, {lastConfirmedAt: nowTs}, {merge: true});

      // W2. [R2.1] 겹치는 관심 상태 정리 — 세 writer 공통 계약.
      //   AUTO_CANCELED + 그 자리의 workDetailCounts pendingCount 반환까지 포함한다.
      srvApplySeatCommitOverlap(tx, overlapPlan, {applicationId, nowTs});

      // W3. CAPACITY-GUARD 카운터 증가 + pending 감소 — atomic (낙관적 잠금 + drift 방지)
      // [Phase 8.1E.2B] pending -1 + confirmed +1 + slot aggregate + TO aggregate 전부 W3 통합
      if (toIdFresh && selectedWorkType) {
        if (slotIdFresh && slotRef && slotFresh?.exists) {
          const w3SlotUpdate: Record<string, unknown> = {
            // [Phase 8.1E.5] workTypeCounts 제거 — workDetailCounts canonical
            // [Phase 8.1E.2B] slot aggregate pending -1 + confirmed +1
            pendingCount: admin.firestore.FieldValue.increment(-1),
            confirmedCount: admin.firestore.FieldValue.increment(1),
          };
          const appWdIdForConfirm = fd.wdId as string | undefined;
          if (appWdIdForConfirm) {
            w3SlotUpdate[`workDetailCounts.${appWdIdForConfirm}.confirmedCount`] =
              admin.firestore.FieldValue.increment(1);
            w3SlotUpdate[`workDetailCounts.${appWdIdForConfirm}.pendingCount`] =
              admin.firestore.FieldValue.increment(-1); // [Phase 8.1E.2B]
          }
          tx.update(slotRef, w3SlotUpdate);
          // [Phase 8.1E.2B] TO totalPending -1 + totalConfirmed +1 도 W3에 통합
          tx.update(db.collection("tos").doc(toIdFresh), {
            totalPending: admin.firestore.FieldValue.increment(-1),
            totalConfirmed: admin.firestore.FieldValue.increment(1),
          });
        } else if (toRef && toFresh?.exists) {
          // non-slot TO: workTypeConfirmedCounts + totalPending/Confirmed [Phase 8.1E.2B]
          tx.update(toRef, {
            [`workTypeConfirmedCounts.${selectedWorkType}`]: admin.firestore.FieldValue.increment(1),
            totalPending: admin.firestore.FieldValue.increment(-1),   // [Phase 8.1E.2B]
            totalConfirmed: admin.firestore.FieldValue.increment(1),  // [Phase 8.1E.2B]
          });
        }
      }

      // W4. Application → CONTRACT_PENDING 선점
      //
      // [R7-PAYROLL-POLICY.3] 확정 = 약속이므로 **근태·급여 기준도 여기서
      //   고정한다.** 이후 사업장이 설정을 바꿔도 이 근무의 계산 기준은 그대로다.
      //   이미 snapshot 이 있으면 덮지 않는다 — 멱등 재호출이 약속을 바꾸면
      //   안 된다(위 `alreadyConfirmed` 경로는 여기 오지도 않지만, 부분 실패
      //   뒤의 재시도까지 포함해 한 번 더 막는다).
      const cfmPolicyUpdate: Record<string, unknown> = {
        status: "CONTRACT_PENDING",
        confirmedAt: admin.firestore.FieldValue.serverTimestamp(),
        confirmedBy: callerUid,
        [CONFIRM_FINALIZE_PENDING_FIELD]: true, // [12-06] batch2 가 지운다 — 남아 있으면 재호출이 batch2 를 마저 한다
        // 규칙이 없는 사업장은 snapshot 을 만들지 않는다 — 없는 것을
        //   기본값으로 채워 "사업장이 정한 기준"처럼 보이게 하지 않는다
        //   (ERROR/ABSENT ≠ DEFAULT). 그 근무는 legacy fallback 으로 돈다. [H-M3] 승인과 같은 공통 함수.
        ...srvCommitmentPolicySnapshotFields(fd, cfmBizSnap.data()),
      };
      tx.update(appRef, cfmPolicyUpdate);

      // 응답용 자동취소 정보 수집 (클라이언트 FCM 알림 발송에 사용)
      txAutoCanceledDetails = overlapPlan.toCancel.map((d) => {
        const data = d.data();
        return {
          id: d.id,
          uid: (data.uid as string) ?? "",
          businessName: (data.businessName as string) ?? "",
          businessId: (data.businessId as string) ?? "",
          selectedWorkType: (data.selectedWorkType as string) ?? "",
          workDateMs: (data.workDate as admin.firestore.Timestamp | undefined)?.toMillis() ?? null,
          toId: (data.toId as string) ?? "",
        };
      });
    });

    if (alreadyConfirmed) {
      // [CROSS-DOMAIN-R5.2A] 멱등 재호출이 **복구 경로**다.
      //
      //   [PII-B4-R1] 여기 있던 신분증 grant 복구 호출은 제거했다.
      //   확정은 더 이상 신분증 열람 권한을 만들지 않는다.
      return {success: true, alreadyConfirmed: true};
    }

    // ── 2. 트랜잭션이 status/confirmedAt/confirmedBy만 업데이트했으므로 appDataPre 재사용 ──
    // [PERF-01] 불필요한 appRef.get() 제거 — appDataPre는 이미 최신 나머지 필드를 포함
    const toId = appDataPre.toId as string | undefined;
    const slotId = appDataPre.slotId as string | undefined;
    const selectedWorkType = appDataPre.selectedWorkType as string | undefined;
    const uid = appDataPre.uid as string;
    const businessName = appDataPre.businessName as string;

    if (!toId) throw new HttpsError("invalid-argument", "toId가 없는 지원서입니다.");

    // ── 3. TO 로드 + 슬롯 로드 병렬 실행 + workEndDate/workDays 계산 ──
    // [PERF-02] toDoc과 slotSnap 읽기를 병렬화하여 직렬 Firestore 왕복 1회 제거
    const [toDoc, slotDocMaybe] = await Promise.all([
      db.collection("tos").doc(toId).get(),
      slotId
        ? db.collection("tos").doc(toId).collection("slots").doc(slotId).get()
        : Promise.resolve(null as admin.firestore.DocumentSnapshot | null),
    ]);
    const toData = toDoc.exists ? toDoc.data()! : undefined;

    const isLongTermApp = appDataPre.applicationType === "longTerm" ||
      (Array.isArray(appDataPre.workDays) && (appDataPre.workDays as string[]).length > 0);

    let computedWorkEndDate: admin.firestore.Timestamp | undefined;
    let computedWorkDays: string[] | undefined;
    // [CONTRACT-PERIOD-RULE] 종료일을 규칙으로 계산했는가 — provenance.
    let periodRuleApplied = false;
    // 지원 때 제시된 종료일과 달라졌다면 그 사실(조용히 넘기지 않는다).
    let periodRevision:
      {presentedMs: number; appliedMs: number; periodType: string} | undefined;

    // [M2-FIX] !appDataPre.workEndDate 조건 제거 — 클라이언트 조작값 무시, 항상 서버 TO 기준 계산
    //
    // [CONTRACT-PERIOD-RULE] 여기에 있던 식(`d.setMonth(d.getMonth() + N)`)을
    //   걷어냈다. 그 식에는 `- 1일` 도 월말 clamp 도 없어서 모든 기간 유형에서
    //   하루 이상 길었고(15일 계약이 16일, 1년이 366일), 게다가 instant 의
    //   **UTC 성분**으로 계산해 KST 자정 기산일이 전날로 읽혔다. 그래서
    //   지원자가 확정 전에 본 날짜와 계약서 날짜가 달랐다.
    //   규칙은 `./contract_period` 하나이고 Dart 쪽과 공유 벡터로 묶여 있다.
    //
    //   **서버 재검증은 그대로 유지한다** — 클라이언트가 보낸 종료일을
    //   신뢰하지 않고 TO 의 `contractPeriodType` 으로 다시 계산한다.
    //   다만 결과가 지원 때 제시된 값과 다르면 **조용히 덮어쓰지 않고**
    //   그 사실을 기록·반환한다(아래 `periodRevision`).
    if (isLongTermApp && toData) {
      const startTs = (appDataPre.desiredStartDate ?? appDataPre.workDate) as admin.firestore.Timestamp;
      const periodType = toData.contractPeriodType as string | undefined;
      if (periodType && periodType !== "custom") {
        const endMs = contractPeriodEndMs(startTs.toMillis(), periodType);
        if (endMs !== null) {
          computedWorkEndDate = admin.firestore.Timestamp.fromMillis(endMs);
          periodRuleApplied = true;
          const presented = appDataPre.workEndDate as
            admin.firestore.Timestamp | undefined;
          // KST 달력일이 다를 때만 "달라졌다"고 말한다 — 같은 날의 다른
          // 시각(기기 자정 vs KST 자정)을 변경으로 부르지 않는다.
          if (presented && srvKstDayStartMs(presented.toMillis()) !== endMs) {
            periodRevision = {
              presentedMs: presented.toMillis(),
              appliedMs: endMs,
              periodType,
            };
          }
        }
      } else if (toData.rangeEnd) {
        computedWorkEndDate = toData.rangeEnd as admin.firestore.Timestamp;
      }
    }
    // [M2-FIX] 클라이언트 workDays 비어있는지 조건 제거 — TO.workDays 있으면 항상 서버값 사용
    if (Array.isArray(toData?.workDays) && (toData!.workDays as string[]).length > 0) {
      computedWorkDays = toData!.workDays as string[];
    }

    // ── 4. 슬롯 closed 체크 ──
    // [6.1A] isContractPendingRetry 시 skip — 이미 첫 시도에서 통과한 상태
    let capacityWarning: {workType: string; required: number; confirmed: number} | undefined;
    if (!isContractPendingRetry && slotId && slotDocMaybe) {
      const slotSnap = slotDocMaybe;
      if (slotSnap.exists) {
        if (slotSnap.data()!.status === "closed") {
          try {
            // [WORKTYPECOUNTS-ROLLBACK-FIX] W3 변경 전체 복원
            // [Phase 8.1E.2B] pending/confirmed/slot aggregate/TO aggregate 모두 역방향
            const rb4 = db.batch();
            rb4.update(appRef, {
              status: "PENDING",
              confirmedAt: admin.firestore.FieldValue.delete(),
              confirmedBy: admin.firestore.FieldValue.delete(),
              [CONFIRM_FINALIZE_PENDING_FIELD]: admin.firestore.FieldValue.delete(), // [F1] 되돌린 뒤 표지 남기지 않음
            });
            if (selectedWorkType) {
              const rb4SlotUpdate: Record<string, unknown> = {
                // [Phase 8.1E.5] workTypeCounts 제거 — workDetailCounts canonical
                pendingCount: admin.firestore.FieldValue.increment(1),   // [Phase 8.1E.2B]
                confirmedCount: admin.firestore.FieldValue.increment(-1), // [Phase 8.1E.2B]
              };
              const rb4AppWdId = appDataPre.wdId as string | undefined;
              if (rb4AppWdId) {
                rb4SlotUpdate[`workDetailCounts.${rb4AppWdId}.confirmedCount`] =
                  admin.firestore.FieldValue.increment(-1);
                rb4SlotUpdate[`workDetailCounts.${rb4AppWdId}.pendingCount`] =
                  admin.firestore.FieldValue.increment(1); // [Phase 8.1E.2B]
              }
              rb4.update(db.collection("tos").doc(toId).collection("slots").doc(slotId), rb4SlotUpdate);
            }
            // [Phase 8.1E.2B] TO aggregate 복원
            rb4.update(db.collection("tos").doc(toId), {
              totalPending: admin.firestore.FieldValue.increment(1),
              totalConfirmed: admin.firestore.FieldValue.increment(-1),
            });
            await rb4.commit();
          } catch (rollbackErr) {
            // [H-2 수정 2026-07-15] 롤백 실패 무시 → 로깅으로 전환
            // 실패 시 APPLICATION=CONTRACT_PENDING 상태 고착 + confirmedCount 부풀림 잔류
            // 운영자가 로그에서 확인해 수동 복구할 수 있도록 명시적 기록
            console.error(`[callableConfirmApplication] 슬롯 closed 롤백 배치 실패 (appId=${appRef.id}):`, rollbackErr);
          }
          throw new HttpsError("failed-precondition", "이미 마감된 슬롯입니다. 슬롯을 재오픈 후 확정해주세요.");
        }
        if (selectedWorkType) {
          const rawWDs = (slotSnap.data()!.workDetails as Record<string, unknown>[] | undefined) ?? [];
          for (const wd of srvCapacityTargetWds(appDataPre, rawWDs, selectedWorkType, false)) {
            if (wd.workType === selectedWorkType) {
              const req = (wd.requiredCount as number | undefined) ?? 0;
              // [Phase 8.1E.5] getWorkDetailCount() 사용 — workTypeCounts 제거
              const {confirmedCount: conf} = getWorkDetailCount(slotSnap.data()!, wd as Record<string, unknown>);
              if (req > 0 && conf >= req) capacityWarning = {workType: selectedWorkType, required: req, confirmed: conf};
              break;
            }
          }
        }
      }
    } else if (toData && selectedWorkType) {
      const confCounts = toData.workTypeConfirmedCounts as Record<string, number> | undefined;
      const conf = (confCounts?.[selectedWorkType]) ?? 0;
      const rawWDs = (toData.workDetails as Record<string, unknown>[] | undefined) ?? [];
      for (const wd of rawWDs) {
        if (wd.workType === selectedWorkType) {
          const req = (wd.requiredCount as number | undefined) ?? 0;
          if (req > 0 && conf >= req) capacityWarning = {workType: selectedWorkType, required: req, confirmed: conf};
          break;
        }
      }
    }

    // ── 5. 배치: statusHistory + 카운터 업데이트 ──
    const batch2 = db.batch();

    const historyEntry: Record<string, unknown> = {
      status: "CONTRACT_PENDING",
      at: Timestamp.now(),
      by: callerUid,
      action: "CONFIRM",
    };
    const batchUpdate: Record<string, unknown> = {
      statusHistory: admin.firestore.FieldValue.arrayUnion(historyEntry),
      ...(confirmReviewProvenance ?? {}),
      [CONFIRM_FINALIZE_PENDING_FIELD]: admin.firestore.FieldValue.delete(), // [12-06] 두 번째 쓰기 완료
    };
    if (message) batchUpdate.confirmMessage = message;
    if (computedWorkEndDate) batchUpdate.workEndDate = computedWorkEndDate;
    if (computedWorkDays) batchUpdate.workDays = computedWorkDays;
    // [CONTRACT-PERIOD-RULE] 이 종료일이 어느 규칙으로 나왔는지 남긴다.
    //   규칙이 또 바뀌는 날, 어느 계약이 어느 규칙으로 만들어졌는지
    //   문서 자체가 말해야 한다.
    if (periodRuleApplied) {
      batchUpdate.workEndDateRuleVersion = CONTRACT_PERIOD_RULE_VERSION;
    }
    if (periodRevision) {
      // 지원 때 화면에 제시된 값을 지우지 않고 함께 보관한다.
      batchUpdate.workEndDatePresentedAtApply =
        admin.firestore.Timestamp.fromMillis(periodRevision.presentedMs);
      batchUpdate.workEndDateRevisedAt = admin.firestore.Timestamp.now();
    }
    batch2.update(appRef, batchUpdate);

    // [Phase 8.1E.2B] TO/slot counter writes moved to W3 transaction (atomic drift prevention)
    // batch2는 statusHistory/workEndDate/confirmMessage 비핵심 데이터만 처리

    // [L56 r4] 확정 알림을 확정 완료 쓰기(batch2)와 **같은 커밋**의 작업으로 접수한다.
    //   예전: 커밋 뒤 직접 쓰기 + 실패 로그(유실 · 재시도 0). 결정적 알림 id 는 그대로(재호출 중복 0).
    //   batch2 가 실패하면 작업도 없다(아래 rollback 경로) — 확정되지 않은 사람에게 알리지 않는다.
    {
      const workDateTs = appDataPre.workDate as admin.firestore.Timestamp | undefined;
      const cfJobRef = db.collection(NOTIF_JOB_COL).doc();
      batch2.create(cfJobRef, srvNotificationJobDoc("direct", {
        sourceKind: "applicationConfirmed",
        sourceId: applicationId,
        recipientUid: uid,
        notificationId: `application_confirmed_${applicationId}`,
        payload: {
          userId: uid,
          type: "applicationConfirmed",
          title: "지원 확정",
          body: `[${businessName}] ${selectedWorkType ?? ""} 지원이 확정되었습니다.`,
          data: {
            applicationId,
            businessId,
            screen: "applicationDetail",
            ...(workDateTs ? {workDateMs: workDateTs.toMillis()} : {}),
          },
          isRead: false,
          createdAt: admin.firestore.FieldValue.serverTimestamp(),
        },
      }));
    }

    try {
      await batch2.commit();
    } catch (batchErr) {
      // [6.1A BULK-CONFIRM-01 FINAL] rbBatch → Conditional Transaction
      // ① A.status == CONTRACT_PENDING 확인 후 복원 (stale overwrite 방지, idempotency 보장)
      // ② B.conflictingAppId == applicationId 확인 후 복원 (provenance 검증, T2 window stale 방지)
      // ③ 이 rbTx 실패 시 → 재호출(isContractPendingRetry)로 batch2 재시도 후 rbTx 재실행 가능
      try {
        await db.runTransaction(async (rbTx) => {
          // ── Phase 1: 모든 reads (writes 전 완료 필수) ──
          const freshA = await rbTx.get(appRef);
          // [12-06] 표지 없는 계약 대기(이미 끝난 확정 · 다른 경로)는 되돌리지 않는다.
          if (!freshA.exists || freshA.data()!.status !== "CONTRACT_PENDING" ||
              freshA.data()![CONFIRM_FINALIZE_PENDING_FIELD] !== true) {
            // 이미 다른 경로로 복구됨 — idempotent skip
            console.warn(
              `[confirmApplication] rbTx skip: A.status=${freshA.data()?.status ?? "missing"}, 이미 복구됨`,
            );
            return;
          }
          // B들 병렬 reads (writes 전 모두 완료)
          const bRefs = txAutoCanceledDetails.map((c) =>
            db.collection("applications").doc(c.id),
          );
          const freshBs = bRefs.length > 0
            ? await Promise.all(bRefs.map((bRef) => rbTx.get(bRef)))
            : [] as admin.firestore.DocumentSnapshot[];

          // ── Phase 2: 모든 writes ──
          const rbNowTs = admin.firestore.Timestamp.now();

          // W1. A → PENDING 복원
          rbTx.update(appRef, {
            status: "PENDING",
            confirmedAt: admin.firestore.FieldValue.delete(),
            confirmedBy: admin.firestore.FieldValue.delete(),
            [CONFIRM_FINALIZE_PENDING_FIELD]: admin.firestore.FieldValue.delete(), // [F1] 되돌린 뒤 표지 남기지 않음
          });

          // W2. 카운터 전체 복원 — W3에서 변경된 모든 counter 역방향 복원
          // [Phase 8.1E.2B] pending/confirmed/slot aggregate/TO aggregate 모두 포함
          if (selectedWorkType) {
            if (slotId) {
              const rbSlotUpdate: Record<string, unknown> = {
                // [Phase 8.1E.5] workTypeCounts 제거 — workDetailCounts canonical
                // [Phase 8.1E.2B] slot aggregate 복원
                pendingCount: admin.firestore.FieldValue.increment(1),
                confirmedCount: admin.firestore.FieldValue.increment(-1),
              };
              const rbAppWdId = appDataPre.wdId as string | undefined;
              if (rbAppWdId) {
                rbSlotUpdate[`workDetailCounts.${rbAppWdId}.confirmedCount`] =
                  admin.firestore.FieldValue.increment(-1);
                rbSlotUpdate[`workDetailCounts.${rbAppWdId}.pendingCount`] =
                  admin.firestore.FieldValue.increment(1); // [Phase 8.1E.2B]
              }
              rbTx.update(db.collection("tos").doc(toId).collection("slots").doc(slotId), rbSlotUpdate);
              // [Phase 8.1E.2B] TO aggregate 복원 (slot 경우 별도 ref)
              rbTx.update(db.collection("tos").doc(toId), {
                totalPending: admin.firestore.FieldValue.increment(1),
                totalConfirmed: admin.firestore.FieldValue.increment(-1),
              });
            } else {
              rbTx.update(db.collection("tos").doc(toId), {
                [`workTypeConfirmedCounts.${selectedWorkType}`]: admin.firestore.FieldValue.increment(-1),
                totalPending: admin.firestore.FieldValue.increment(1),    // [Phase 8.1E.2B]
                totalConfirmed: admin.firestore.FieldValue.increment(-1), // [Phase 8.1E.2B]
              });
            }
          }

          // W3. B 조건부 복원 — status + conflictingAppId provenance 검증
          for (let i = 0; i < txAutoCanceledDetails.length; i++) {
            const freshB = freshBs[i];
            if (!freshB.exists) continue;
            const bStatus = freshB.data()!.status as string;
            const bConflictId = freshB.data()!.conflictingAppId as string | undefined;
            // T2 window stale check: 다른 operation이 B를 수정했거나 다른 이유로 취소됐으면 skip
            if (bStatus !== "AUTO_CANCELED" || bConflictId !== applicationId) {
              console.warn(
                `[confirmApplication] B(${txAutoCanceledDetails[i].id}) rbTx skip: ` +
                `status=${bStatus}, conflictId=${bConflictId ?? "none"}`,
              );
              continue;
            }
            rbTx.update(bRefs[i], {
              status: "PENDING",
              conflictingAppId:    admin.firestore.FieldValue.delete(),
              conflictingBusiness: admin.firestore.FieldValue.delete(),
              conflictingTime:     admin.firestore.FieldValue.delete(),
              cancelReason:        admin.firestore.FieldValue.delete(),
              canceledAt:          admin.firestore.FieldValue.delete(),
              statusHistory: admin.firestore.FieldValue.arrayUnion({
                status: "PENDING",
                at:     rbNowTs,
                by:     "SYSTEM",
                action: "RESTORED",
                reason: "CONFIRMATION_ROLLBACK",
              }),
            });
          }
        });
        console.warn(
          `[confirmApplication] rbTx 완료: A→PENDING, B ${txAutoCanceledDetails.length}건 조건부 복원`,
        );
      } catch (rollbackErr) {
        // rbTx 실패 시: A=CONTRACT_PENDING, B=AUTO_CANCELED 상태 잔류
        // → callableConfirmApplication 재호출 시 isContractPendingRetry 경로로 batch2 재시도 가능
        // → batch2 재시도 성공 시 정상 완료 / 실패 시 rbTx 재실행으로 deterministic 복구
        console.error("[confirmApplication] rbTx 실패 — 재호출(isContractPendingRetry)로 복구 가능:", rollbackErr);
      }
      throw batchErr;
    }

    // ── 6. 슬롯 상태 재계산 (open ↔ full) ──
    if (slotId) {
      try {
        const slotRef2 = db.collection("tos").doc(toId).collection("slots").doc(slotId);
        await db.runTransaction(async (tx2) => {
          const s = await tx2.get(slotRef2);
          if (!s.exists || s.data()!.status === "closed" || s.data()!.isManualClosed === true) return;
          const confirmedNow = (s.data()!.confirmedCount as number | undefined) ?? 0;
          const wds = (s.data()!.workDetails as Record<string, unknown>[] | undefined) ?? [];
          const totalReq = wds.reduce((acc, d) => acc + ((d.requiredCount as number | undefined) ?? 0), 0);
          if (totalReq <= 0) return;
          const newStatus = confirmedNow >= totalReq ? "full" : "open";
          if (s.data()!.status !== newStatus) tx2.update(slotRef2, {status: newStatus});
        });
      } catch (e) {
        console.warn(`[confirmApplication] 슬롯 상태 재계산 실패 (${slotId}):`, e);
      }
    }

    // ── 7. 확정 알림 발송 (근무자) ──
    // [SYSTEM-INTEGRATION-R2.1] 결정적 문서 id + create().
    //   mutation 자체는 멱등(alreadyConfirmed / isContractPendingRetry)인데
    //   알림만 .add()라서, batch2 실패 후 재호출하면 확정은 한 번인데 알림이
    //   두 번 갔다. event의 side effect까지 멱등이어야 한다.
    //   callableApproveApplicationForReview의 [RELIABILITY-01]과 같은 패턴 —
    //   ALREADY_EXISTS(6)는 정상, 그 외만 기록한다.
    // [L56 r4] 확정 알림은 위 batch2 의 작업이 만든다(같은 결정적 id) — 커밋 뒤 알림 쓰기 0.

    // ── 8. [PII-B4-R1] 신분증 사전동의 Auto-Grant 제거 ──────────────
    //
    //   확정은 "이 사람과 일하기로 했다"는 사실이지 "지금 이 사람의
    //   신분증 원본을 볼 이유가 있다"는 뜻이 아니었다. 그런데도 확정마다
    //   7일짜리 열람 권한이 자동으로 섰고, 근로자 상세를 여는 것만으로
    //   원본이 발급됐다.
    //
    //   원본이 실제로 필요한 목적은 하나다 — 등록된 세무 identity와
    //   현재 신분증을 대조하는 것. 그 목적은 관리자가 명시적으로 요청할
    //   때 callableGetTaxIdentityIdCardUrl 이 현재 문서 버전에 묶어 연다.
    //
    //   좌석·카운터·계약·근태·급여는 이 제거의 영향을 받지 않는다.

    const workDateTsForReturn = appDataPre.workDate as admin.firestore.Timestamp | undefined;
    const desiredStartTs = appDataPre.desiredStartDate as admin.firestore.Timestamp | undefined;
    return {
      success: true,
      alreadyConfirmed: false,
      capacityWarning: capacityWarning ?? null,
      // 트랜잭션 내 원자적으로 AUTO_CANCELED된 충돌 PENDING 목록 (클라이언트 FCM 알림 참조용)
      autoCanceledDetails: txAutoCanceledDetails,
      appInfo: {
        toId,
        uid,
        businessId,
        businessName: businessName ?? "",
        startTime: (appDataPre.startTime as string | undefined) ?? "",
        endTime: (appDataPre.endTime as string | undefined) ?? "",
        workDateMs: workDateTsForReturn?.toMillis() ?? 0,
        isLongTerm: isLongTermApp,
        startDateMs: isLongTermApp
          ? ((desiredStartTs ?? workDateTsForReturn)?.toMillis() ?? 0)
          : null,
        workEndDateMs: computedWorkEndDate ? computedWorkEndDate.toMillis() : null,
        workDays: computedWorkDays ?? null,
      },
      // [CONTRACT-PERIOD-RULE] 지원 때 제시된 종료일과 달라졌으면 호출자가
      //   그 자리에서 알 수 있어야 한다. 조용히 덮어쓰지 않는다.
      //   (수정 전에 만들어진 PENDING 지원서가 여기로 온다.)
      periodRevision: periodRevision
        ? {
          presentedMs: periodRevision.presentedMs,
          appliedMs: periodRevision.appliedMs,
          periodType: periodRevision.periodType,
          ruleVersion: CONTRACT_PERIOD_RULE_VERSION,
          // [R7-전환 CPT-A] 일괄 확정에서 이 고지가 여러 번 뜬다.
          //   날짜만 있으면 어느 건인지 귀속되지 않는다.
          applicantName:
            (appDataPre.applicantName as string | undefined) ?? null,
        }
        : null,
    };
  }
);
