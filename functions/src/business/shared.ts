// business/shared.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).

/**
 * [R7-P4.4E.11A §5] 이 경로가 **이 사업장이 소유한** Storage object 인가.
 *
 *   왜 필요한가: hard delete cascade 는 Firestore 에 적힌 이미지 URL 에서
 *   경로를 뽑아 Admin SDK 로 지웠다. Admin SDK 는 Storage rules 를 우회한다.
 *   그런데 `mainImageUrl`·`imageUrls[]`·`transportImageUrls[]` 와
 *   `businesses/{id}/workTypes` 의 이미지 필드는 사업장 관리자가 클라이언트에서
 *   **직접 쓸 수 있다.** 그래서 거기에 남의 네임스페이스 경로를 적어 두고
 *   자기 사업장을 삭제하면, 그 cascade 가 타인의 신분증 object 를 지웠다.
 *   포인터(`idCardImagePath`)와 `isIdVerified` 는 그대로 남아 "제출 완료"로
 *   보이는데 파일만 없어지는 상태가 가능했다.
 *
 *   그래서 삭제 권한을 **경로로** 좁힌다. 지울 수 있는 것은 정확히
 *   `businesses/{businessId}/` 아래뿐이다.
 *
 * @param {string} businessId 소유 사업장
 * @param {unknown} p 검사할 경로
 * @return {boolean} 이 사업장 소유 경로인가
 */
function srvIsOwnedBusinessStoragePath(
  businessId: string, p: unknown
): boolean {
  if (typeof businessId !== "string" || businessId.length === 0) return false;
  // businessId 자체가 경로 조각을 품으면 접두 비교가 무의미해진다.
  if (businessId.includes("/") || businessId.includes("..")) return false;
  if (typeof p !== "string" || p.length === 0 || p.length > 500) return false;
  if (p.includes("..")) return false;
  const prefix = `businesses/${businessId}/`;
  if (!p.startsWith(prefix)) return false;
  return p.length > prefix.length;
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  srvIsOwnedBusinessStoragePath,
};
