// read_bundle/shared.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError} from "firebase-functions/v2/https";
type AhbResult = {ok: true; data: unknown} | {ok: false; code: string; message?: string};

/**
 * 섹션 하나의 결과를 성공/실패 표식으로 바꾼다(실패를 빈 값으로 바꾸지 않는다).
 * @param {Promise<unknown>} p 섹션 작업
 * @param {string} label 로그 이름
 * @return {Promise<AhbResult>} 결과
 */
async function srvAhbSettle(p: Promise<unknown>, label: string): Promise<AhbResult> {
  try {
    return {ok: true, data: await p};
  } catch (e) {
    if (e instanceof HttpsError) return {ok: false, code: e.code, message: e.message};
    console.error(`[adminHomeBundle] ${label} 실패:`, e);
    return {ok: false, code: "internal"};
  }
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  AhbResult,
  srvAhbSettle,
};
