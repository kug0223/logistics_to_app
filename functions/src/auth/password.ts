// auth/password.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError} from "firebase-functions/v2/https";
import {Timestamp} from "firebase-admin/firestore";
import * as admin from "firebase-admin";
import type * as NodemailerNs from "nodemailer";
import * as crypto from "crypto";
import * as https from "https";
import {isNewCohortUser as skIsNewCohortUser} from "./signup_core";
import {onCall} from "../common/callable";
import {srvLegacyClosed} from "../common/errors";
import {db} from "../common/firebase";
import {srvIsForeignIdentity} from "../common/tax_identity";
import {requireAuth, requireSuperAdmin} from "../common/guard";

// ── [R8-P8 / P8.1] 콜드 스타트에 대해 알아낸 것 ────────────────────
//
//   DEV TRUE COLD 3회 실측(2.5초 중앙)의 구성은 이랬다.
//
//     플랫폼 provisioning        ~1040ms   통제 불가
//     Node 부팅 + 의존성 import   ~820ms   nodemailer 지연화로 일부 회수
//     framework ready → handler  ~660ms   통제 불가
//     첫 Firestore 호출           ~690ms   아래 참조
//     우리 index.js 본문(2.2MB)     11ms   — 쪼갤 이유가 없다
//
//   첫 Firestore 호출 690ms 를 모듈 로드와 겹쳐 지우는 warmup 을 넣어 봤고,
//   핸들러가 내는 비용은 690ms → 30ms 로 실제로 줄었다. 그런데 그 warmup 은
//   존재하지 않는 문서를 read 하는 것이었고, Firestore 는 없는 문서 조회도
//   document read 1건으로 과금한다. 콜드 인스턴스마다 read 가 하나씩 붙는다.
//
//   end-to-end 콜드가 줄었다는 증거는 끝내 얻지 못했다(플랫폼 편차 ±900ms).
//   확인되지 않은 이득을 위해 확실한 과금을 떠안지 않기로 하고 되돌렸다.
//
//   [PROD 재판정] Production 에 실사용 트래픽이 생긴 뒤 다시 볼 것:
//     · minInstances — 지금은 전 함수 0. 유휴 1개가 월 무료 CPU-초의 13배다.
//     · memory/cpu   — 현재 256Mi/1. 콜드 rss 는 ~180MB 로 여유가 크지 않다.
//     · 첫 진입 함수 — 홈 first-paint 가 콜러블 4~5개를 병렬로 부른다.
//       체감은 그중 가장 느린 콜드 하나가 정한다.
//
//   [OPEN-R8P8-COLD-E2E-UNVERIFIED] BACKLOG-PERF

const _gmailUser = process.env.GMAIL_USER;
const _gmailPassword = process.env.GMAIL_APP_PASSWORD;

// [R8-P8] nodemailer 는 비밀번호 재설정 메일 한 곳에서만 쓴다.
//   top-level import 로 두면 236개 함수가 전부 로드 비용을 낸다 —
//   실측으로 콜드 스타트의 약 8%였다. 쓰는 핸들러에서만 가져온다.
//
//   transporter 는 여전히 인스턴스당 1회만 만든다. 모듈 캐시와 이 캐시가
//   겹쳐서, warm 요청은 import 도 생성도 다시 하지 않는다.
let _emailTransporterCache: NodemailerNs.Transporter | null | undefined;

async function _getEmailTransporter(): Promise<NodemailerNs.Transporter | null> {
  if (_emailTransporterCache !== undefined) return _emailTransporterCache;
  if (!_gmailUser || !_gmailPassword) {
    _emailTransporterCache = null;
    return null;
  }
  const mod = await import("nodemailer");
  // CJS 모듈을 동적 import 하면 named export 가 잡힐 때도, default 뒤에만
  //   있을 때도 있다. 둘 다 받는다.
  const createTransport = mod.createTransport ?? mod.default.createTransport;
  _emailTransporterCache = createTransport({
    service: "gmail",
    auth: {user: _gmailUser, pass: _gmailPassword},
  });
  return _emailTransporterCache;
}

// ═══════════════════════════════════════════════════════════
// 🔑 비밀번호 재설정 코드 발송
// ═══════════════════════════════════════════════════════════

export const sendPasswordResetCode = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const username = request.data.username as string | undefined;
    const email = request.data.email as string | undefined;

    if (!username || !email) {
      throw new HttpsError("invalid-argument", "아이디와 이메일을 입력해주세요.");
    }

    // Firestore에서 username으로 사용자 조회
    const snapshot = await db
      .collection("users")
      .where("username", "==", username)
      .limit(1)
      .get();

    // 열거 공격 방지: username 존재 여부와 무관하게 동일 메시지 반환
    if (snapshot.empty) {
      throw new HttpsError("not-found", "아이디 또는 이메일이 일치하지 않습니다.");
    }

    const userData = snapshot.docs[0].data();
    const storedEmail = userData.email as string | undefined;

    if (!storedEmail || storedEmail.toLowerCase() !== email.toLowerCase()) {
      throw new HttpsError("invalid-argument", "아이디 또는 이메일이 일치하지 않습니다.");
    }

    // [R8-P8] lazy import — 실패/미설정 판정은 이전과 같은 자리, 같은 메시지다.
    const emailTransporter = await _getEmailTransporter();
    if (!emailTransporter || !_gmailUser) {
      throw new HttpsError("internal", "이메일 서비스 설정이 누락되었습니다.");
    }

    const code = String(crypto.randomInt(100000, 999999));
    const expiresAt = new Date(Date.now() + 5 * 60 * 1000);

    // 60초 재발송 쿨다운 체크 + set을 트랜잭션으로 묶어 동시 요청 차단
    const pwResetDoc = db.collection("passwordResetCodes").doc(username);
    await db.runTransaction(async (tx) => {
      const existingDoc = await tx.get(pwResetDoc);
      if (existingDoc.exists) {
        const existingData = existingDoc.data();
        const createdAt =
          (existingData?.createdAt as Timestamp | undefined)?.toDate();
        if (createdAt && Date.now() - createdAt.getTime() < 60 * 1000) {
          throw new HttpsError(
            "resource-exhausted",
            "인증번호는 1분 후에 다시 요청할 수 있습니다."
          );
        }
      }
      tx.set(pwResetDoc, {
        code,
        uid: snapshot.docs[0].id,
        expiresAt: Timestamp.fromDate(expiresAt),
        createdAt: Timestamp.now(),
        attempts: 0,
      });
    });

    await emailTransporter.sendMail({
      from: `"ALfit" <${_gmailUser}>`,
      to: storedEmail,
      subject: "[ALfit] 비밀번호 재설정 인증 코드",
      html: `
        <div style="font-family: sans-serif; max-width: 480px; margin: 0 auto;">
          <h2 style="color: #1565C0;">ALfit 비밀번호 재설정</h2>
          <p>아래 인증 코드를 입력해주세요.</p>
          <div style="background: #E3F2FD; padding: 24px; text-align: center;
                      border-radius: 12px; margin: 24px 0;">
            <span style="font-size:36px;font-weight:bold;
                         letter-spacing:8px;color:#1565C0;">${code}</span>
          </div>
          <p style="color: #888; font-size: 13px;">
            인증 코드는 발송 후 5분 동안 유효합니다.<br>
            본인이 요청하지 않은 경우 이 메일을 무시하세요.
          </p>
        </div>
      `,
    });

    console.log(`✅ [비밀번호 재설정] 코드 발송 완료: ${username.slice(0, 2)}***`);
    return {success: true};
  }
);

// ═══════════════════════════════════════════════════════════
// 🔑 비밀번호 재설정 코드 검증 및 변경
// ═══════════════════════════════════════════════════════════

export const resetPasswordWithCode = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const username = request.data.username as string | undefined;
    const code = request.data.code as string | undefined;
    const newPassword = request.data.newPassword as string | undefined;

    if (!username || !code || !newPassword) {
      throw new HttpsError("invalid-argument", "필수 항목이 누락되었습니다.");
    }
    if (username.length > 50) {
      throw new HttpsError("invalid-argument", "아이디 형식이 올바르지 않습니다.");
    }
    if (!/^\d{6}$/.test(code)) {
      throw new HttpsError("invalid-argument", "인증코드는 6자리 숫자여야 합니다.");
    }

    const pwRegex = /^(?=.*[a-zA-Z])(?=.*\d)(?=.*[!@#$%^&*(),.?":{}|<>]).{8,}$/;
    if (!pwRegex.test(newPassword)) {
      throw new HttpsError(
        "invalid-argument",
        "비밀번호는 8자 이상이며 영문·숫자·특수문자를 포함해야 합니다."
      );
    }

    const docRef = db.collection("passwordResetCodes").doc(username);

    // 읽기+업데이트를 트랜잭션으로 묶어 병렬 요청에 의한 브루트포스 제한 우회 차단
    // [server_300 · 판정298 F298-02] 오답 횟수 증가·상한/만료 삭제는 **거래를 성공 커밋**한 뒤 거래 밖에서 오류를 돌려준다.
    //   예전에는 tx.update/tx.delete 를 예약한 직후 거래 callback 안에서 throw 해서 그 쓰기가 버려졌다 — 오답 6회 뒤에도
    //   attempts=0 · 문서 유지(제한 무력화). 쓰기가 없는 거절(문서 없음·사용됨·데이터 오류)은 예전처럼 안에서 던진다.
    const now = admin.firestore.Timestamp.now();
    let resolvedUid: string | undefined;
    const codeFail = await db.runTransaction(async (tx): Promise<HttpsError | null> => {
      const doc = await tx.get(docRef);
      if (!doc.exists) {
        throw new HttpsError("not-found", "인증 코드를 먼저 요청해주세요.");
      }
      const data = doc.data();
      if (!data) {
        throw new HttpsError("not-found", "인증 코드를 찾을 수 없습니다.");
      }
      const expiresAtRaw = data.expiresAt;
      if (!expiresAtRaw || !(expiresAtRaw instanceof Timestamp)) {
        throw new HttpsError("internal", "만료 시간 데이터 오류");
      }
      const expiresAt = expiresAtRaw.toDate();
      const attempts = (data.attempts as number) ?? 0;

      // 이미 사용된 코드 거부
      if (data.used === true) {
        throw new HttpsError("invalid-argument", "이미 사용된 인증 코드입니다. 다시 요청해주세요.");
      }
      if (attempts >= 5) {
        tx.delete(docRef);
        return new HttpsError(
          "resource-exhausted",
          "인증 시도 횟수를 초과했습니다. 다시 시도해주세요."
        );
      }
      if (new Date() > expiresAt) {
        tx.delete(docRef);
        return new HttpsError("deadline-exceeded", "인증 코드가 만료되었습니다. 다시 요청해주세요.");
      }
      if (data.code !== code) {
        tx.update(docRef, {attempts: admin.firestore.FieldValue.increment(1)});
        return new HttpsError("invalid-argument", "인증번호가 일치하지 않습니다.");
      }
      // 검증 성공 → sendPasswordResetCode가 저장한 uid 추출 (users 재조회 불필요)
      resolvedUid = data.uid as string | undefined;
      tx.update(docRef, {used: true, usedAt: now});
      return null;
    });
    if (codeFail) throw codeFail; // 커밋된 뒤에 돌려준다

    if (!resolvedUid) {
      // [특이사항] 이전에 발급된 코드(uid 필드 없는 레거시 문서)에 대한 폴백 처리
      // sendPasswordResetCode 배포 후 5분(코드 만료) 이내에만 발생 가능
      const userSnapshot = await db
        .collection("users")
        .where("username", "==", username)
        .limit(1)
        .get();
      if (userSnapshot.empty) {
        throw new HttpsError("not-found", "사용자를 찾을 수 없습니다.");
      }
      resolvedUid = userSnapshot.docs[0].id;
    }
    const uid = resolvedUid;

    // 비밀번호 재사용 금지 — 최근 5개 이력 비교
    // [AUD-7 M-2 · server_298] 이력은 **서버 전용 문서** password_history/{uid}(rules catch-all 거부)에 scrypt(항목마다 salt)로 둔다.
    //   예전: users/{uid}.passwordHistory 에 sha256(pw+uid) — 본인 users 문서와 함께 기기로 내려가 오프라인 추측이 빨랐다.
    //   옛 sha256 항목은 비교에만 쓰고(재사용 금지 의미 유지) 이 재설정 성공 때 users 문서에서 지운다(새 형식으로 옮기지 않는다 —
    //   원문이 없어 옮길 수 없다 · 이번 새 비밀번호만 새 형식으로 쌓인다).
    const legacyHash = crypto.createHash("sha256")
      .update(newPassword + uid)
      .digest("hex");

    const userDoc = await db.collection("users").doc(uid).get();
    const legacyHistory: string[] = Array.isArray(userDoc.data()?.passwordHistory) ?
      (userDoc.data()!.passwordHistory as unknown[]).filter((x): x is string => typeof x === "string") : [];
    const histRef = db.collection("password_history").doc(uid);
    const histSnap = await histRef.get();
    const entries: Array<{s: string; h: string}> = Array.isArray(histSnap.get("entries")) ?
      (histSnap.get("entries") as unknown[]).filter((e): e is {s: string; h: string} =>
        !!e && typeof (e as {s?: unknown}).s === "string" && typeof (e as {h?: unknown}).h === "string") : [];
    const scryptHex = (pw: string, saltHex: string) =>
      crypto.scryptSync(pw, Buffer.from(saltHex, "hex"), 32, {N: 16384, r: 8, p: 1}).toString("hex");
    const reused = legacyHistory.includes(legacyHash) ||
      entries.some((e) => crypto.timingSafeEqual(Buffer.from(scryptHex(newPassword, e.s), "hex"), Buffer.from(e.h, "hex")));

    if (reused) {
      throw new HttpsError(
        "already-exists",
        "이전에 사용한 비밀번호는 사용할 수 없습니다. 다른 비밀번호를 입력해주세요."
      );
    }

    // Firebase Admin SDK로 비밀번호 변경
    await admin.auth().updateUser(uid, {password: newPassword});

    // 비밀번호 변경 성공 → 코드 문서 최종 삭제 (used 마킹 해제 불가 보장)
    await docRef.delete();

    // [PERF] 세션 무효화 + 비밀번호 이력 업데이트 병렬 처리
    // revokeRefreshTokens 실패는 비치명적 — allSettled로 이력 업데이트는 반드시 완료
    const newSalt = crypto.randomBytes(16).toString("hex");
    const updatedEntries = [{s: newSalt, h: scryptHex(newPassword, newSalt)}, ...entries].slice(0, 5);
    const histBatch = db.batch();
    histBatch.set(histRef, {entries: updatedEntries, alg: "scrypt-N16384-r8-p1-32", updatedAt: admin.firestore.FieldValue.serverTimestamp()});
    histBatch.update(db.collection("users").doc(uid), {passwordHistory: admin.firestore.FieldValue.delete()});
    const [revokeResult, historyResult] = await Promise.allSettled([
      admin.auth().revokeRefreshTokens(uid),
      histBatch.commit(),
    ]);
    if (revokeResult.status === "rejected") {
      console.error(`[resetPasswordWithCode] revokeRefreshTokens 실패 (uid=${uid}):`, revokeResult.reason);
    }
    if (historyResult.status === "rejected") {
      throw historyResult.reason;
    }

    // [마스킹] username 전체 노출 방지 (sendPasswordResetCode와 동일 기준 적용)
    console.log(`✅ [비밀번호 재설정] 완료: ${username.slice(0, 2)}***`);
    return {success: true};
  }
);

// ═══════════════════════════════════════════════════════════
// 📱 NCP SENS SMS 인증 (휴대폰 문자 인증)
// ═══════════════════════════════════════════════════════════
//
// 🔧 연결 방법:
//   firebase functions:config:set \
//     sens.service_id="YOUR_SERVICE_ID" \
//     sens.access_key="YOUR_ACCESS_KEY" \
//     sens.secret_key="YOUR_SECRET_KEY" \
//     sens.from_number="01000000000"
//
//   또는 .env 파일:
//     SENS_SERVICE_ID=...
//     SENS_ACCESS_KEY=...
//     SENS_SECRET_KEY=...
//     SENS_FROM_NUMBER=...
// ═══════════════════════════════════════════════════════════

// NCP SENS API 설정 — 나중에 환경변수로 주입
const SENS_SERVICE_ID = process.env.SENS_SERVICE_ID ?? "PLACEHOLDER_SERVICE_ID";
const SENS_ACCESS_KEY = process.env.SENS_ACCESS_KEY ?? "PLACEHOLDER_ACCESS_KEY";
const SENS_SECRET_KEY = process.env.SENS_SECRET_KEY ?? "PLACEHOLDER_SECRET_KEY";
const SENS_FROM_NUMBER = process.env.SENS_FROM_NUMBER ?? "01000000000";
const SENS_ENABLED = SENS_SERVICE_ID !== "PLACEHOLDER_SERVICE_ID";

/** NCP SENS HMAC-SHA256 서명 생성 */
function makeSensSignature(
  method: string,
  url: string,
  timestamp: string
): string {
  const message = `${method} ${url}\n${timestamp}\n${SENS_ACCESS_KEY}`;
  return crypto
    .createHmac("sha256", SENS_SECRET_KEY)
    .update(message)
    .digest("base64");
}

/** NCP SENS로 SMS 발송 (promise wrapper) */
async function sendSensSms(to: string, content: string): Promise<void> {
  if (!SENS_ENABLED) {
    console.log(`[SENS MOCK] SMS to ${to.slice(0, 3)}****${to.slice(-4)}: [코드 마스킹]`);
    return;
  }

  const timestamp = Date.now().toString();
  const urlPath = `/sms/v2/services/${SENS_SERVICE_ID}/messages`;
  const signature = makeSensSignature("POST", urlPath, timestamp);

  const body = JSON.stringify({
    type: "SMS",
    contentType: "COMM",
    countryCode: "82",
    from: SENS_FROM_NUMBER,
    content,
    messages: [{to: to.replace(/^0/, "").replace(/-/g, "")}],
  });

  await new Promise<void>((resolve, reject) => {
    const req = https.request(
      {
        hostname: "sens.apigw.ntruss.com",
        path: urlPath,
        method: "POST",
        timeout: 10000,
        headers: {
          "Content-Type": "application/json; charset=utf-8",
          "x-ncp-apigw-timestamp": timestamp,
          "x-ncp-iam-access-key": SENS_ACCESS_KEY,
          "x-ncp-apigw-signature-v2": signature,
        },
      },
      (res) => {
        let data = "";
        res.on("data", (chunk) => (data += chunk));
        res.on("end", () => {
          if (res.statusCode === 202) {
            resolve();
          } else {
            reject(new Error(`SENS API error ${res.statusCode}: ${data}`));
          }
        });
      }
    );
    req.on("error", reject);
    req.on("timeout", () => { req.destroy(); reject(new Error("SENS API timeout")); });
    req.write(body);
    req.end();
  });
}

// ── resetPasswordWithPass — 닫힘(판정278 §2 · CF:20635 customToken) ───────
//   옛 PASS passToken(SHA ciHash) → username 매칭 → custom token 경로다. clean cutover 에서
//   verifyPassAuth 의 resetPassword 목적이 닫혀 passToken 이 더 발급되지 않고, 새 계정은
//   비밀번호가 없다. 옛 QA 의 비밀번호 복구는 OTP 경로(외국인)·관리자 경로가 남는다.
export const resetPasswordWithPass = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async () => {
    throw srvLegacyClosed("LEGACY_PASS_FLOW_CLOSED");
  }
);

// ── callableSendOtpForPasswordReset ──────────────────────────────────────────
// 외국인 USER 비밀번호 찾기 1단계: 아이디로 사용자 특정 → 등록 전화번호로 OTP 발송
// [AUTH-FIX §2] 외국인은 ciHash 없음 → PASS 불가 → OTP 기반 복구 경로
//
// 보안 설계:
//   - contactPhone ?? authPhone 우선순위 (CF 전용 쓰기 필드 — client write 차단)
//   - OTP 문서에 purpose:'password_reset' + boundUid 바인딩 → 다른 계정 재사용 불가
//   - Account enumeration 완화: 모든 실패 경로에 동일 메시지 적용
//   - 1분 재발송 방지 트랜잭션
//
// Input:  { username: string }
// Output: { maskedPhone: string }  — e.g. "010-****-1234"
export const callableSendOtpForPasswordReset = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const {username} = request.data as {username?: string};
    const GENERIC_ERR = "입력한 정보를 확인할 수 없어요.";

    if (!username || typeof username !== "string" || username.trim().length === 0) {
      throw new HttpsError("invalid-argument", GENERIC_ERR);
    }

    // 1. username → 사용자 조회
    const userSnap = await db.collection("users")
      .where("username", "==", username.trim())
      .limit(1)
      .get();

    if (userSnap.empty) {
      // timing attack 완화: 300ms 딜레이
      await new Promise<void>((r) => setTimeout(r, 300));
      throw new HttpsError("not-found", GENERIC_ERR);
    }

    const userDoc = userSnap.docs[0];
    const userData = userDoc.data();
    const uid = userDoc.id;

    // [ALFIT-AUTH-KAKAO-ONBOARDING.1] 옛 QA(비밀번호) 전용 — 새 흐름 계정(비밀번호 없음)은 대상 아님.
    //   빈 username 은 위 trim 검사에서 이미 거부된다.
    if (skIsNewCohortUser(userData)) {
      await new Promise<void>((r) => setTimeout(r, 300));
      throw new HttpsError("permission-denied", GENERIC_ERR);
    }
    // 2. 외국인 여부 확인 — foreignIdentityFingerprint(신규) 또는 foreignIdNumber(레거시) 존재 기준
    if (!srvIsForeignIdentity(userData)) {
      // 내국인은 PASS 인증 경로 사용 — account enumeration 방지를 위해 동일 메시지
      await new Promise<void>((r) => setTimeout(r, 300));
      throw new HttpsError("permission-denied", GENERIC_ERR);
    }

    // 3. Recovery phone: contactPhone(OTP 검증 완료 CF 전용) > authPhone
    const rawPhone = (userData["contactPhone"] ?? userData["authPhone"]) as string | undefined;
    if (!rawPhone) {
      console.warn(`[callableSendOtpForPasswordReset] recovery phone 없음: uid=${uid}`);
      throw new HttpsError("not-found", GENERIC_ERR);
    }
    const normalizedPhone = rawPhone.replace(/[-\s]/g, "");

    // 4. 1분 재발송 방지 + OTP 생성 (트랜잭션)
    const code = String(crypto.randomInt(100000, 999999));
    const expiredAt = new Date(Date.now() + 5 * 60 * 1000); // 5분 유효

    const verDoc = db.collection("sms_verifications").doc(normalizedPhone);
    await db.runTransaction(async (tx) => {
      const existing = await tx.get(verDoc);
      if (existing.exists) {
        const createdAt = (existing.data()?.["createdAt"] as Timestamp | undefined)?.toDate();
        if (createdAt && Date.now() - createdAt.getTime() < 60_000) {
          throw new HttpsError("resource-exhausted", "1분 후 다시 시도해주세요.");
        }
      }
      tx.set(verDoc, {
        code,
        expiredAt: Timestamp.fromDate(expiredAt),
        createdAt:  Timestamp.now(),
        attempts:   0,
        purpose:    "password_reset",
        boundUid:   uid,
      });
    });

    // 5. SMS 발송 (SENS 인프라 재사용)
    await sendSensSms(normalizedPhone, `[ALFit] 비밀번호 재설정 인증번호: ${code} (5분 유효)`);
    console.log(
      `✅ [callableSendOtpForPasswordReset] 발송 완료: uid=${uid}, ` +
      `phone=${normalizedPhone.slice(0, 3)}****${normalizedPhone.slice(-4)}`
    );

    // 6. 마스킹된 전화번호 반환 — 전체 번호 노출 금지
    const masked = normalizedPhone.length >= 8
      ? `${normalizedPhone.slice(0, 3)}-****-${normalizedPhone.slice(-4)}`
      : `${normalizedPhone.slice(0, 3)}****`;
    return {maskedPhone: masked};
  }
);

// ── callableResetPasswordWithOtp ─────────────────────────────────────────────
// 외국인 USER 비밀번호 찾기 2단계: OTP 검증 → Custom Token 발급
// [AUTH-FIX §2] OTP security binding 검증:
//   purpose === 'password_reset' + boundUid === target uid → 다른 계정 OTP 재사용 불가
//   단일 사용 (검증 성공 즉시 문서 삭제)
//
// Input:  { username: string, code: string }
// Output: { customToken: string }
export const callableResetPasswordWithOtp = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const {username, code} = request.data as {username?: string; code?: string};
    const GENERIC_ERR = "입력한 정보를 확인할 수 없어요.";

    if (!username || !code || typeof username !== "string" || typeof code !== "string" ||
        username.trim().length === 0) {
      throw new HttpsError("invalid-argument", GENERIC_ERR);
    }
    if (!/^\d{6}$/.test(code)) {
      throw new HttpsError("invalid-argument", "인증번호가 올바르지 않습니다.");
    }

    // 1. username → 사용자 조회
    const userSnap = await db.collection("users")
      .where("username", "==", username.trim())
      .limit(1)
      .get();

    if (userSnap.empty) {
      throw new HttpsError("not-found", GENERIC_ERR);
    }

    const userDoc = userSnap.docs[0];
    const userData = userDoc.data();
    const uid = userDoc.id;

    // [ALFIT-AUTH-KAKAO-ONBOARDING.1] 옛 QA(비밀번호) 전용 — 새 흐름 계정에 비밀번호·custom token 경로를 열지 않는다.
    if (skIsNewCohortUser(userData)) {
      throw new HttpsError("permission-denied", GENERIC_ERR);
    }
    // 2. 외국인 여부 확인 — foreignIdentityFingerprint(신규) 또는 foreignIdNumber(레거시) 존재 기준
    if (!(userData["foreignIdentityFingerprint"] ?? userData["foreignIdNumber"])) {
      throw new HttpsError("permission-denied", GENERIC_ERR);
    }

    // 3. Recovery phone 획득
    const rawPhone = (userData["contactPhone"] ?? userData["authPhone"]) as string | undefined;
    if (!rawPhone) {
      throw new HttpsError("not-found", GENERIC_ERR);
    }
    const normalizedPhone = rawPhone.replace(/[-\s]/g, "");

    // 4. OTP 검증 (트랜잭션 — 동시 요청 레이스 컨디션 방어)
    const verDoc = db.collection("sms_verifications").doc(normalizedPhone);
    // [server_300 · 판정298 F298-02 같은 꼴] 오답 횟수 증가·만료 삭제를 거래 성공 커밋 뒤 거래 밖에서 오류로 돌려준다
    //   (예전에는 callback 안 throw 로 그 쓰기가 버려져 현재 앱의 OTP 재설정 경로도 오답 제한이 무력화됐다).
    const otpFail = await db.runTransaction(async (tx): Promise<HttpsError | null> => {
      const snap = await tx.get(verDoc);
      if (!snap.exists) {
        throw new HttpsError(
          "not-found",
          "인증번호가 발송되지 않았거나 만료되었습니다. 다시 시도해주세요."
        );
      }

      const data = snap.data()!;
      const attempts: number = (data["attempts"] as number) ?? 0;
      if (attempts >= 5) {
        throw new HttpsError("resource-exhausted", "시도 횟수를 초과했습니다. 재발송해주세요.");
      }

      const expiredAt = (data["expiredAt"] as Timestamp | undefined)?.toDate();
      if (!expiredAt || new Date() > expiredAt) {
        tx.delete(verDoc);
        return new HttpsError("deadline-exceeded", "인증번호가 만료되었습니다. 재발송해주세요.");
      }

      // purpose + uid 바인딩 검증 — 다른 계정의 OTP를 이 계정에 사용하는 시도 차단
      if (data["purpose"] !== "password_reset") {
        throw new HttpsError("permission-denied", GENERIC_ERR);
      }
      if (data["boundUid"] !== uid) {
        console.warn(
          `[callableResetPasswordWithOtp] boundUid 불일치: ` +
          `boundUid=${data["boundUid"]}, requested uid=${uid}`
        );
        throw new HttpsError("permission-denied", GENERIC_ERR);
      }

      if (data["code"] !== code) {
        tx.update(verDoc, {attempts: admin.firestore.FieldValue.increment(1)});
        return new HttpsError("invalid-argument", "인증번호가 올바르지 않습니다.");
      }

      // 검증 성공 — 단일 사용(일회용) 즉시 삭제
      tx.delete(verDoc);
      return null;
    });
    if (otpFail) throw otpFail; // 커밋된 뒤에 돌려준다

    // 5. Custom Token 발급 → 클라이언트에서 signInWithCustomToken → updatePassword
    const customToken = await admin.auth().createCustomToken(uid);
    console.log(`✅ [callableResetPasswordWithOtp] customToken 발급: uid=${uid}`);
    return {customToken};
  }
);

// cleanExpiredPassTokens 제거 — Firestore TTL 정책으로 대체
// 설정: Firebase 콘솔 → Firestore → TTL → passTokens 컬렉션, expiresAt 필드

// ── adminResetForeignPassword ────────────────────────────────
// 슈퍼어드민 전용 — 외국인 근로자 비밀번호 임시 초기화 (ISSUE-03)
// Input:  { userId: string }
// Output: { tempPassword: string }
export const adminResetForeignPassword = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    await requireSuperAdmin(callerUid, "슈퍼관리자 권한이 필요합니다.");

    const {userId} = request.data as {userId?: string};
    if (!userId) throw new HttpsError("invalid-argument", "userId가 필요합니다.");

    const targetDoc = await db.collection("users").doc(userId).get();
    if (!targetDoc.exists) throw new HttpsError("not-found", "사용자를 찾을 수 없습니다.");

    const userData = targetDoc.data()!;
    // [ALFIT-AUTH-KAKAO-ONBOARDING.1] 옛 QA 전용 — 새 흐름 계정에 임시 비밀번호(password factor)를 만들지 않는다.
    if (skIsNewCohortUser(userData)) {
      throw new HttpsError("failed-precondition", "카카오로 가입한 계정은 비밀번호가 없습니다.");
    }
    // [MEDIUM-3] USER 역할만 허용 — 데이터 이상으로 BUSINESS_ADMIN에 foreignIdNumber가 있어도 차단
    // srv-common-ok: 대상 계정의 역할 확인(호출자 인가 아님)
    if (userData.role !== "USER") {
      throw new HttpsError("failed-precondition", "USER 역할 계정만 비밀번호 초기화가 가능합니다.");
    }
    // [특이사항] 내국인은 PASS CI 기반 비밀번호 찾기 사용 — 이 CF는 외국인 전용
    // foreignIdentityFingerprint(신규) 또는 foreignIdNumber(레거시) 존재 기준
    if (!srvIsForeignIdentity(userData)) {
      throw new HttpsError("failed-precondition", "내국인 사용자는 이 기능을 사용할 수 없습니다.");
    }
    // [LOW-01] active 상태가 아닌 계정 비밀번호 초기화 차단 — rejected 계정 재활성화 오용 방지
    if (userData.accountStatus !== "active") {
      throw new HttpsError("failed-precondition", "승인된 계정만 비밀번호를 초기화할 수 있습니다.");
    }

    // 혼동 없는 문자만 사용 (O/0, I/l/1 제외), crypto.randomInt으로 암호학적 안전성 보장
    const chars = "ABCDEFGHJKMNPQRSTUVWXYZabcdefghjkmnpqrstuvwxyz23456789";
    let tempPassword = "";
    for (let i = 0; i < 8; i++) {
      tempPassword += chars[crypto.randomInt(0, chars.length)];
    }

    await admin.auth().updateUser(userId, {password: tempPassword});

    // [SEC-07] 사용자 이름 평문 로그 제거 (PII 마스킹)
    console.log(`[adminResetForeignPassword] 슈퍼어드민 ${callerUid}가 ${userId}의 비밀번호 초기화`);
    // [HIGH-02] tempPassword 반환 — 클라이언트가 관리자에게 임시 비밀번호를 표시해야 함
    return {success: true, tempPassword};
  }
);
