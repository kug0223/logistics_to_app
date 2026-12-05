/**
 * [IMG1 · 판정302 §6] 근로자 공고 목록 카드 대표 이미지 — 사업장 공개 사진 → 서버 썸네일 → 공고(TO) 스냅샷.
 *
 *   경로: businesses/{id}.mainImageUrl(클라 필드 · 신뢰 안 함)
 *     → 서버 검증(현재 bucket · 정확한 businesses/{id}/<파일>.jpg 단일 단계 · 등록 객체 메타데이터 · 다운로드 토큰 일치 · JPEG decoder 성공)
 *     → 서버 생성 256px 정사각(가운데 자르기) JPEG q75 파생 파일 `businesses/{id}/public/thumb256_<원본 sha256 앞 20>.jpg`
 *     → 서버 전용 상태 문서 `business_public_images/{id}`(version 단조 증가)
 *     → 그 사업장 공고(TO) 스냅샷 `businessImageThumbnailUrl` · `businessImageSourcePath` · `businessImageVersion`
 *
 *   하지 않는 것: 업무사진·외부 URL·다른 사업장 사진 대체 0 · 원본 대용량 fallback 0 · license/·users/·public/ 를 원본으로 받기 0.
 *   썸네일 실패·거절 = 상태 문서에 이유만 남기고 공고에는 URL 없음(앱은 업무유형 아이콘 자리표시).
 *
 *   외부 의존: jpeg-js(순수 JS · 의존 0) 하나 — `defaultThumbCodec()` 안에서 지연 require(시험 폐포 로더가 이 파일을 그대로 불러도 안전).
 */
import * as crypto from "crypto";

/** 서버 전용 상태 컬렉션(rules: 클라 읽기·쓰기 0). */
export const BIZ_IMAGE_STATE_COL = "business_public_images";
/** 썸네일 한 변(px) — 카드 72dp × DPR 3 = 216 을 덮는 최소 2의 배수 근처 값. */
export const BIZ_THUMB_EDGE = 256;
/** JPEG 품질 — 256px 사진 평균 10–25KB. */
export const BIZ_THUMB_QUALITY = 75;
/** 원본 상한(바이트) — 업로드 callable 의 5MB 제한보다 조금 넉넉하게. */
export const BIZ_SOURCE_MAX_BYTES = 6 * 1024 * 1024;
/** decoder 해상도 상한(메가픽셀) — 압축 폭탄 방어. */
export const BIZ_SOURCE_MAX_MP = 30;
/** 원본 최소 변(px). */
export const BIZ_SOURCE_MIN_EDGE = 32;
/** 썸네일 Cache-Control(토큰 URL 은 내용이 바뀌면 경로가 바뀐다 — 같은 경로 = 같은 바이트). */
export const BIZ_THUMB_CACHE_CONTROL = "public, max-age=604800";
/** 교체 뒤 옛 파생 파일을 지우기 전 유예(진행 중인 다른 생성분 보호). */
export const BIZ_THUMB_GC_GRACE_MS = 10 * 60 * 1000;

export const TO_IMG_URL = "businessImageThumbnailUrl";
export const TO_IMG_SOURCE = "businessImageSourcePath";
export const TO_IMG_VERSION = "businessImageVersion";
/** 공고 문서의 서버 소유 이미지 필드 — 생성 시 클라 값 삭제 · 수정 허용 목록 밖 · rules SUPER_ADMIN 직접쓰기 차단. */
export const TO_IMAGE_FIELDS: readonly string[] = [TO_IMG_URL, TO_IMG_SOURCE, TO_IMG_VERSION];

const STORAGE_HOST = "firebasestorage.googleapis.com";
const BIZ_ID_RE = /^[A-Za-z0-9_-]{1,128}$/;
const FILE_NAME_RE = /^[A-Za-z0-9_-]{1,100}\.(jpg|jpeg)$/;
const TOKEN_RE = /^[A-Za-z0-9-]{8,128}$/;

/** 사업장 파생 파일 폴더(이 사업장 소유 · 서버만 씀). */
export function bizThumbPrefix(businessId: string): string {
  return `businesses/${businessId}/public/`;
}

export type ParsedMainImage =
  {ok: true; path: string; token: string} |
  {ok: false; reason: string};

/**
 * mainImageUrl 을 **이 사업장의 공개 대표사진 원본 경로**로 환원한다(형식만 · 객체 확인은 따로).
 *
 * @param {unknown} raw 사업장 문서 값
 * @param {string} businessId 정확한 소유 사업장
 * @param {string} bucketName 현재 기본 bucket 이름
 * @return {ParsedMainImage} 경로·토큰 또는 거절 이유
 */
export function parseBusinessMainImageUrl(
  raw: unknown, businessId: string, bucketName: string
): ParsedMainImage {
  if (typeof businessId !== "string" || !BIZ_ID_RE.test(businessId)) return {ok: false, reason: "BAD_BUSINESS_ID"};
  if (typeof raw !== "string" || raw.length === 0) return {ok: false, reason: "NOT_STRING"};
  if (raw.length > 2048) return {ok: false, reason: "TOO_LONG"};
  let u: URL;
  try {
    u = new URL(raw);
  } catch (_) {
    return {ok: false, reason: "BAD_URL"};
  }
  if (u.protocol !== "https:") return {ok: false, reason: "NOT_HTTPS"};
  if (u.hostname !== STORAGE_HOST || u.port !== "" || u.username !== "" || u.password !== "") {
    return {ok: false, reason: "BAD_HOST"};
  }
  // 경로 전체가 한 조각으로 인코딩된 객체 이름이어야 한다(/o/ 뒤 슬래시 0).
  const m = u.pathname.match(/^\/v0\/b\/([^/]+)\/o\/([^/]+)$/);
  if (!m) return {ok: false, reason: "BAD_PATH_SHAPE"};
  if (m[1] !== bucketName) return {ok: false, reason: "WRONG_BUCKET"};
  let path: string;
  try {
    path = decodeURIComponent(m[2]);
  } catch (_) {
    return {ok: false, reason: "BAD_ENCODING"};
  }
  // 이 사업장 바로 아래 파일 하나만 — license/ · public/ · users/ · 다른 사업장 · 이중 인코딩(% 남음) · 역슬래시 · .. 은 모두 여기서 빠진다.
  const prefix = `businesses/${businessId}/`;
  if (!path.startsWith(prefix)) return {ok: false, reason: "NOT_THIS_BUSINESS"};
  const name = path.slice(prefix.length);
  if (name.includes("/")) return {ok: false, reason: "NOT_PUBLIC_IMAGE_PATH"};
  if (!FILE_NAME_RE.test(name)) {
    return {ok: false, reason: /\.(png|webp|gif|heic|heif)$/i.test(name) ? "UNSUPPORTED_FORMAT" : "BAD_FILE_NAME"};
  }
  if (u.searchParams.get("alt") !== "media") return {ok: false, reason: "NOT_MEDIA_URL"};
  const token = u.searchParams.get("token") ?? "";
  if (!TOKEN_RE.test(token)) return {ok: false, reason: "NO_TOKEN"};
  return {ok: true, path, token};
}

export interface RawImage { width: number; height: number; data: Uint8Array }
export interface ThumbCodec {
  decodeJpeg(buf: Uint8Array): RawImage;
  encodeJpeg(img: RawImage, quality: number): Uint8Array;
}

/**
 * jpeg-js 코덱(지연 require). EXIF 회전은 적용하지 않는다 — 앱 업로드(flutter_image_compress)가 회전을 반영하고 EXIF 를 지운 JPEG 를 보낸다.
 * @return {ThumbCodec} 코덱
 */
export function defaultThumbCodec(): ThumbCodec {
  // eslint-disable-next-line @typescript-eslint/no-var-requires
  const jpeg = require("jpeg-js");
  return {
    decodeJpeg: (buf) => {
      const d = jpeg.decode(buf, {useTArray: true, formatAsRGBA: true,
        maxResolutionInMP: BIZ_SOURCE_MAX_MP, maxMemoryUsageInMB: 256});
      return {width: d.width, height: d.height, data: d.data};
    },
    encodeJpeg: (img, q) => {
      const out = jpeg.encode({width: img.width, height: img.height, data: img.data}, q);
      return out.data as Uint8Array;
    },
  };
}

/**
 * 가운데 정사각 자르기 + 면적 평균 축소(RGBA → RGBA · 알파 255).
 * @param {RawImage} src 원본 RGBA
 * @param {number} edge 목표 한 변(원본 짧은 변보다 크면 짧은 변)
 * @return {RawImage} 정사각 RGBA
 */
export function cropResizeSquare(src: RawImage, edge: number): RawImage {
  const side = Math.min(src.width, src.height);
  const out = Math.max(1, Math.min(edge, side));
  const ox0 = Math.floor((src.width - side) / 2);
  const oy0 = Math.floor((src.height - side) / 2);
  const data = new Uint8Array(out * out * 4);
  for (let y = 0; y < out; y++) {
    const sy0 = oy0 + Math.floor(y * side / out);
    const sy1 = Math.max(sy0 + 1, oy0 + Math.floor((y + 1) * side / out));
    for (let x = 0; x < out; x++) {
      const sx0 = ox0 + Math.floor(x * side / out);
      const sx1 = Math.max(sx0 + 1, ox0 + Math.floor((x + 1) * side / out));
      let r = 0; let g = 0; let b = 0; let n = 0;
      for (let sy = sy0; sy < sy1; sy++) {
        let i = (sy * src.width + sx0) * 4;
        for (let sx = sx0; sx < sx1; sx++, i += 4) {
          r += src.data[i]; g += src.data[i + 1]; b += src.data[i + 2]; n++;
        }
      }
      const o = (y * out + x) * 4;
      data[o] = Math.round(r / n); data[o + 1] = Math.round(g / n); data[o + 2] = Math.round(b / n); data[o + 3] = 255;
    }
  }
  return {width: out, height: out, data};
}

/** Storage 파일 최소 인터페이스(Admin SDK File · 시험 가짜 공통). */
export interface ThumbFile {
  getMetadata(): Promise<[Record<string, any>, ...unknown[]]>;
  download(): Promise<[Buffer, ...unknown[]]>;
  save(data: Buffer, opts: Record<string, unknown>): Promise<unknown>;
  delete(): Promise<unknown>;
}
export interface ThumbBucket {
  name: string;
  file(path: string): ThumbFile;
  getFiles(q: {prefix: string}): Promise<[Array<{name: string; metadata?: Record<string, any>}>, ...unknown[]]>;
}

export type ThumbResult =
  {status: "ready"; sourcePath: string; thumbPath: string; thumbUrl: string; width: number; height: number; bytes: number} |
  {status: "rejected" | "failed"; reason: string; sourcePath?: string};

const is404 = (e: any) => e && (e.code === 404 || /No such object/i.test(String(e.message ?? "")));

/**
 * 대표사진 URL 을 검증하고 썸네일을 만든다(같은 원본 바이트 → 같은 경로 · 이미 있으면 다시 쓰지 않는다).
 *   rejected = 다시 해도 같은 결과(형식·소유·객체 내용) · failed = 일시 오류(재시도 대상).
 *
 * @param {ThumbBucket} bucket 현재 기본 bucket
 * @param {ThumbCodec} codec JPEG 코덱
 * @param {string} businessId 사업장
 * @param {unknown} mainImageUrl 사업장 문서 값
 * @return {Promise<ThumbResult>} 결과
 */
export async function buildBusinessThumb(
  bucket: ThumbBucket, codec: ThumbCodec, businessId: string, mainImageUrl: unknown
): Promise<ThumbResult> {
  const p = parseBusinessMainImageUrl(mainImageUrl, businessId, bucket.name);
  if (!p.ok) return {status: "rejected", reason: p.reason};
  const src = bucket.file(p.path);
  let meta: Record<string, any>;
  try {
    [meta] = await src.getMetadata();
  } catch (e) {
    if (is404(e)) return {status: "rejected", reason: "OBJECT_MISSING", sourcePath: p.path};
    return {status: "failed", reason: "METADATA_ERROR", sourcePath: p.path};
  }
  const ct = String(meta?.contentType ?? "");
  if (!/^image\/jpe?g$/i.test(ct)) return {status: "rejected", reason: "BAD_CONTENT_TYPE", sourcePath: p.path};
  const size = Number(meta?.size ?? NaN);
  if (!Number.isFinite(size) || size <= 0 || size > BIZ_SOURCE_MAX_BYTES) {
    return {status: "rejected", reason: "BAD_SIZE", sourcePath: p.path};
  }
  // 등록 객체 확인: URL 의 토큰이 그 객체에 서버가 발급한 다운로드 토큰 중 하나여야 한다.
  const tokens = String(meta?.metadata?.firebaseStorageDownloadTokens ?? "").split(",").map((s) => s.trim()).filter(Boolean);
  if (!tokens.includes(p.token)) return {status: "rejected", reason: "TOKEN_MISMATCH", sourcePath: p.path};
  let buf: Buffer;
  try {
    [buf] = await src.download();
  } catch (e) {
    if (is404(e)) return {status: "rejected", reason: "OBJECT_MISSING", sourcePath: p.path};
    return {status: "failed", reason: "DOWNLOAD_ERROR", sourcePath: p.path};
  }
  if (!buf || buf.length < 4 || buf.length > BIZ_SOURCE_MAX_BYTES ||
      buf[0] !== 0xFF || buf[1] !== 0xD8 || buf[2] !== 0xFF) {
    return {status: "rejected", reason: "NOT_JPEG", sourcePath: p.path};
  }
  let img: RawImage;
  try {
    img = codec.decodeJpeg(buf);
  } catch (_) {
    return {status: "rejected", reason: "DECODE_FAILED", sourcePath: p.path};
  }
  if (!img || img.width < BIZ_SOURCE_MIN_EDGE || img.height < BIZ_SOURCE_MIN_EDGE) {
    return {status: "rejected", reason: "TOO_SMALL", sourcePath: p.path};
  }
  const digest = crypto.createHash("sha256").update(buf).digest("hex").slice(0, 20);
  const thumbPath = `${bizThumbPrefix(businessId)}thumb${BIZ_THUMB_EDGE}_${digest}.jpg`;
  const tf = bucket.file(thumbPath);
  // 같은 원본이면 같은 파생 파일 — 이미 있고 토큰이 있으면 재사용(중복 이벤트·재처리 멱등).
  let token = "";
  let bytes = 0;
  let edge = 0;
  try {
    const [tm] = await tf.getMetadata();
    const t = String(tm?.metadata?.firebaseStorageDownloadTokens ?? "").split(",")[0].trim();
    if (TOKEN_RE.test(t)) {
      token = t; bytes = Number(tm?.size ?? 0); edge = Number(tm?.metadata?.alfitEdge ?? 0);
    }
  } catch (e) {
    if (!is404(e)) return {status: "failed", reason: "THUMB_METADATA_ERROR", sourcePath: p.path};
  }
  if (!token) {
    let out: Uint8Array;
    try {
      const sq = cropResizeSquare(img, BIZ_THUMB_EDGE);
      edge = sq.width;
      out = codec.encodeJpeg(sq, BIZ_THUMB_QUALITY);
    } catch (_) {
      return {status: "rejected", reason: "ENCODE_FAILED", sourcePath: p.path};
    }
    token = crypto.randomUUID();
    bytes = out.length;
    try {
      await tf.save(Buffer.from(out), {
        resumable: false,
        metadata: {
          contentType: "image/jpeg",
          cacheControl: BIZ_THUMB_CACHE_CONTROL,
          metadata: {firebaseStorageDownloadTokens: token, alfitKind: "biz_thumb", alfitEdge: String(edge),
            alfitSourcePath: p.path},
        },
      });
    } catch (_) {
      return {status: "failed", reason: "THUMB_SAVE_ERROR", sourcePath: p.path};
    }
  }
  const thumbUrl = `https://${STORAGE_HOST}/v0/b/${bucket.name}/o/${encodeURIComponent(thumbPath)}?alt=media&token=${token}`;
  return {status: "ready", sourcePath: p.path, thumbPath, thumbUrl, width: edge, height: edge, bytes};
}

/**
 * 상태 문서 → 공고 **생성** 필드(tx.set 용 평문). 상태가 없으면 아무 필드도 넣지 않는다(옛 문서와 같은 꼴 → 자리표시).
 * @param {Record<string, unknown> | undefined} state business_public_images 문서
 * @return {Record<string, unknown>} 넣을 필드
 */
export function bizImageCreateFields(state: Record<string, unknown> | undefined): Record<string, unknown> {
  if (!state || typeof state.version !== "number") return {};
  const out: Record<string, unknown> = {[TO_IMG_VERSION]: state.version};
  if (state.status === "ready" && typeof state.thumbUrl === "string" && typeof state.sourcePath === "string") {
    out[TO_IMG_URL] = state.thumbUrl;
    out[TO_IMG_SOURCE] = state.sourcePath;
  }
  return out;
}

/**
 * 상태 문서 → 공고 **갱신** 필드(update 용 · 사진 없음/실패는 URL·원본 경로 삭제).
 * @param {Record<string, unknown> | undefined} state 상태 문서
 * @param {unknown} deleteSentinel FieldValue.delete()
 * @return {Record<string, unknown> | null} 상태 없으면 null(건드리지 않음)
 */
export function bizImageUpdateFields(
  state: Record<string, unknown> | undefined, deleteSentinel: unknown
): Record<string, unknown> | null {
  if (!state || typeof state.version !== "number") return null;
  const c = bizImageCreateFields(state);
  return {
    [TO_IMG_VERSION]: state.version,
    [TO_IMG_URL]: TO_IMG_URL in c ? c[TO_IMG_URL] : deleteSentinel,
    [TO_IMG_SOURCE]: TO_IMG_SOURCE in c ? c[TO_IMG_SOURCE] : deleteSentinel,
  };
}

/** 이 공고가 상태 문서와 이미 같은가(같으면 쓰지 않는다). */
function toImageInSync(to: Record<string, unknown>, state: Record<string, unknown>): boolean {
  const c = bizImageCreateFields(state);
  return to[TO_IMG_VERSION] === state.version &&
    (to[TO_IMG_URL] ?? null) === (c[TO_IMG_URL] ?? null) &&
    (to[TO_IMG_SOURCE] ?? null) === (c[TO_IMG_SOURCE] ?? null);
}

/** 정규화된 원본 키(빈 값 = 사진 없음). */
export function mainImageKey(v: unknown): string {
  return typeof v === "string" ? v.trim() : "";
}

export interface ThumbSyncDeps {
  db: any; // FirebaseFirestore.Firestore | 시험 가짜
  bucket: ThumbBucket;
  codec: ThumbCodec;
  deleteSentinel: unknown; // FieldValue.delete()
  serverTimestamp: unknown; // FieldValue.serverTimestamp()
  nowMs: () => number;
  log?: (msg: string) => void;
  /** 한 쪽(page)·한 거래에서 다루는 공고 수. */
  pageSize?: number;
}

export interface ThumbSyncOutcome {
  action: "unchanged" | "stale" | "written" | "business_deleted";
  status?: string;
  reason?: string;
  version?: number;
  tosUpdated: number;
  tosScanned: number;
  gcDeleted: number;
}

/**
 * 사업장 하나의 대표사진 상태를 **지금 문서 값**으로 맞추고, 그 사업장 공고 전부에 반영한다.
 *   - 매번 사업장 문서를 새로 읽는다(역순·중복 이벤트 수렴). 상태 기록 거래에서 다시 읽어 그 사이 값이 바뀌었으면 쓰지 않는다(stale).
 *   - version 은 상태 문서에서 +1(단조). 공고 갱신은 쪽마다 거래로 상태 문서를 다시 읽어 **최신 상태**만 쓴다(옛 버전 역행 0).
 *   - 전부 반영된 뒤에만 유예 지난 옛 파생 파일을 지운다.
 *
 * @param {ThumbSyncDeps} d 의존
 * @param {string} businessId 사업장
 * @param {{force?: boolean}} opt force = 원본 키가 같아도 다시 만든다(backfill · failed 재시도)
 * @return {Promise<ThumbSyncOutcome>} 결과
 */
export async function syncBusinessPublicImage(
  d: ThumbSyncDeps, businessId: string, opt: {force?: boolean} = {}
): Promise<ThumbSyncOutcome> {
  const log = d.log ?? (() => undefined);
  const bizRef = d.db.collection("businesses").doc(businessId);
  const stateRef = d.db.collection(BIZ_IMAGE_STATE_COL).doc(businessId);
  const out: ThumbSyncOutcome = {action: "unchanged", tosUpdated: 0, tosScanned: 0, gcDeleted: 0};
  if (!BIZ_ID_RE.test(businessId)) return out;
  const [bizSnap, stateSnap] = await Promise.all([bizRef.get(), stateRef.get()]);
  if (!bizSnap.exists) {
    // 사업장 삭제: 이 사업장 파생 폴더와 상태 문서만 정리(접두 = 정확히 businesses/{id}/public/).
    out.action = "business_deleted";
    out.gcDeleted = await gcThumbs(d, businessId, null, 0);
    if (stateSnap.exists) await stateRef.delete();
    return out;
  }
  const key = mainImageKey(bizSnap.get("mainImageUrl"));
  const prev = stateSnap.exists ? stateSnap.data() as Record<string, unknown> : undefined;
  const same = prev && prev.sourceKey === key && prev.status !== "failed";
  let state: Record<string, unknown> | undefined = prev;
  if (!same || opt.force) {
    const r: ThumbResult = key === "" ?
      {status: "rejected", reason: "NO_IMAGE"} :
      await buildBusinessThumb(d.bucket, d.codec, businessId, key);
    const status = key === "" ? "none" : r.status;
    const committed = await d.db.runTransaction(async (tx: any) => {
      const [b, s] = await Promise.all([tx.get(bizRef), tx.get(stateRef)]);
      if (!b.exists || mainImageKey(b.get("mainImageUrl")) !== key) return null; // 그 사이 바뀜 — 새 이벤트가 맡는다
      const cur = s.exists ? s.data() as Record<string, unknown> : undefined;
      const curVersion = typeof cur?.version === "number" ? cur.version as number : 0;
      // 이미 같은 결과면 version 을 올리지 않는다(force 재처리 멱등).
      if (cur && cur.sourceKey === key && cur.status === status && cur.thumbUrl === (r.status === "ready" ? r.thumbUrl : null)) {
        return cur;
      }
      const next: Record<string, unknown> = {
        businessId, version: curVersion + 1, sourceKey: key, status,
        reason: r.status === "ready" ? null : r.reason,
        sourcePath: r.sourcePath ?? null,
        thumbPath: r.status === "ready" ? r.thumbPath : null,
        thumbUrl: r.status === "ready" ? r.thumbUrl : null,
        width: r.status === "ready" ? r.width : null,
        height: r.status === "ready" ? r.height : null,
        bytes: r.status === "ready" ? r.bytes : null,
        updatedAt: d.serverTimestamp,
      };
      tx.set(stateRef, next);
      return next;
    });
    if (!committed) {
      out.action = "stale";
      log(`[bizThumb] ${businessId} 처리 중 대표사진이 바뀜 — 새 이벤트에 맡김`);
      return out;
    }
    state = committed;
    out.action = "written";
    log(`[bizThumb] ${businessId} status=${status}${r.status === "ready" ? "" : " reason=" + r.reason} v=${committed.version}`);
  }
  if (!state) return out;
  out.status = String(state.status);
  out.reason = state.reason == null ? undefined : String(state.reason);
  out.version = state.version as number;
  // 공고 반영(쪽 단위 거래 · 상태를 거래 안에서 다시 읽는다).
  const pageSize = d.pageSize ?? 100;
  let last: any = null;
  for (;;) {
    let q = d.db.collection("tos").where("businessId", "==", businessId).limit(pageSize);
    if (last) q = q.startAfter(last);
    const page = await q.get();
    if (page.empty) break;
    last = page.docs[page.docs.length - 1];
    out.tosScanned += page.size;
    const refs = page.docs
      .filter((s: any) => s.get("isDeleted") !== true && !toImageInSync(s.data(), state as Record<string, unknown>))
      .map((s: any) => s.ref);
    if (refs.length > 0) {
      out.tosUpdated += await d.db.runTransaction(async (tx: any) => {
        const s = await tx.get(stateRef);
        const cur = s.exists ? s.data() as Record<string, unknown> : undefined;
        const fields = bizImageUpdateFields(cur, d.deleteSentinel);
        if (!fields || !cur) return 0;
        const snaps = await tx.getAll(...refs);
        let n = 0;
        for (const ts of snaps) {
          if (!ts.exists || ts.get("isDeleted") === true || toImageInSync(ts.data(), cur)) continue;
          tx.update(ts.ref, fields);
          n++;
        }
        return n;
      });
    }
    if (page.size < pageSize) break;
  }
  // 반영이 끝난 뒤에만 옛 파생 파일 정리(현재 파일 · 유예 안 지난 파일은 남긴다).
  out.gcDeleted = await gcThumbs(d, businessId, (state.thumbPath as string | null) ?? null, BIZ_THUMB_GC_GRACE_MS);
  return out;
}

/**
 * 이 사업장 파생 폴더에서 현재 파일이 아니고 유예가 지난 파일을 지운다.
 * @param {ThumbSyncDeps} d 의존
 * @param {string} businessId 사업장
 * @param {string | null} keepPath 남길 현재 파일
 * @param {number} graceMs 생성 뒤 유예
 * @return {Promise<number>} 지운 수
 */
async function gcThumbs(d: ThumbSyncDeps, businessId: string, keepPath: string | null, graceMs: number): Promise<number> {
  const prefix = bizThumbPrefix(businessId);
  let files: Array<{name: string; metadata?: Record<string, any>}> = [];
  try {
    [files] = await d.bucket.getFiles({prefix});
  } catch (e) {
    (d.log ?? (() => undefined))(`[bizThumb] ${businessId} 파생 목록 실패 — 정리 건너뜀`);
    return 0;
  }
  let n = 0;
  for (const f of files) {
    if (!f.name.startsWith(prefix) || f.name === keepPath) continue;
    const created = Date.parse(String(f.metadata?.timeCreated ?? ""));
    if (graceMs > 0 && !(Number.isFinite(created) && d.nowMs() - created >= graceMs)) continue;
    try {
      await d.bucket.file(f.name).delete();
      n++;
    } catch (e) {
      if (!is404(e)) (d.log ?? (() => undefined))(`[bizThumb] ${f.name} 삭제 실패 — 다음 정리에서 다시`);
    }
  }
  return n;
}
