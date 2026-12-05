// auth/account_lookup.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError} from "firebase-functions/v2/https";
import {onCall} from "../common/callable";
import {db} from "../common/firebase";
import {isSuperAdmin} from "../common/guard";

// [Phase 6] approveForeignWorker, rejectForeignWorker, callableResetAccountStatus 제거 완료.
// V3 외국인 가입: callableRecordTermsConsent가 4가지 조건 확인 후 자동으로 active 전환.
// 수동 승인/거절/재검토 경로 없음.

// ── callableFindUsername ──────────────────────────────────────
// 아이디 찾기 (이름 + 전화번호) — 비인증 가능, App Check 필수
// [M-3] 클라이언트 직접 쿼리 대체 — users 문서 PII 노출 차단
// [특이사항] 비인증 가능 — 아이디를 분실한 사용자는 로그인 불가이므로 비인증 경로 필수.
//   이름+전화번호 조합이 있어야 호출 가능 → 전화번호 열거 공격은 이름까지 알아야 해 실용성 낮음.
//   반환값은 username만 — 개인정보(phone, address 등) 미포함. App Check로 자동화 공격 차단.
// [BUG-P1 FIX] authPhone/contactPhone/phone 3개 필드 병렬 쿼리
//   REG-2 이후 phone 단독 쿼리로는 누락 발생 — authPhone(PASS) / contactPhone(OTP) 우선 탐색.
// [AUTH-FIX §4] 복수 계정 지원 — 동일 이름+전화번호에 USER+BUSINESS_ADMIN 등 복수 계정 존재 시
//   uid 기준 deduplicate 후 전체 반환. SUPER_ADMIN은 일반 아이디 찾기 대상 제외.
// Input:  { name: string, phone: string }
// Output: { accounts: Array<{username: string, role: string}> }
export const callableFindUsername = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const {name, phone} = request.data as {name?: string; phone?: string};
    if (!name || !phone) {
      throw new HttpsError("invalid-argument", "name과 phone이 필요합니다.");
    }
    const nameTrimmed = name.trim();
    const phoneTrimmed = phone.trim();
    // authPhone(PASS 본인인증), contactPhone(OTP 인증), phone(레거시) 순으로 병렬 탐색
    // limit(1) 제거 — 복수 계정 지원을 위해 limit(10)으로 확장
    const [snapAuth, snapContact, snapPhone] = await Promise.all([
      db.collection("users")
        .where("name", "==", nameTrimmed)
        .where("authPhone", "==", phoneTrimmed)
        .limit(10)
        .get(),
      db.collection("users")
        .where("name", "==", nameTrimmed)
        .where("contactPhone", "==", phoneTrimmed)
        .limit(10)
        .get(),
      db.collection("users")
        .where("name", "==", nameTrimmed)
        .where("phone", "==", phoneTrimmed)
        .limit(10)
        .get(),
    ]);

    // uid 기준 deduplicate — 같은 User가 authPhone/contactPhone/phone 여러 쿼리에 중복 hit 가능
    const seen = new Set<string>();
    const accounts: Array<{username: string; role: string}> = [];
    // [ALFIT-AUTH-KAKAO-ONBOARDING.1] 카카오 가입 계정은 아이디가 없다 — 역할만 알려 '카카오로 가입' 안내.
    const providerAccounts: Array<{provider: string; role: string}> = [];
    for (const snap of [snapAuth, snapContact, snapPhone]) {
      for (const doc of snap.docs) {
        if (seen.has(doc.id)) continue;
        seen.add(doc.id);
        const data = doc.data();
        const role = (data["role"] as string | undefined) ?? "";
        // SUPER_ADMIN은 일반 아이디 찾기 결과에서 제외
        if (isSuperAdmin(data)) continue;
        const username = (data["username"] as string | undefined) ?? "";
        if (!username) {
          if (data["signupSource"] === "kakao_v1") providerAccounts.push({provider: "kakao", role});
          continue;
        }
        accounts.push({username, role});
      }
    }
    return {accounts, providerAccounts};
  }
);
