// common/server_time.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {onCall} from "./callable";

// ═══════════════════════════════════════════════════════════
// 🕐 서버 시각 반환 (기기 시간 변조 감지용)
// ═══════════════════════════════════════════════════════════

export const getServerTime = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async () => {
    return {serverTimeMs: Date.now()};
  }
);
