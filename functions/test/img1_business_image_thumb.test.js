'use strict';
/**
 * [IMG1 · 판정302 §6] 공고 카드 대표 이미지 — 사업장 공개 사진 → 서버 256px 썸네일 → 공고 스냅샷.
 *   A: 원본 URL 검증(현재 bucket · 정확 businessId · license/·public/·users/·외부·인코딩 우회 거절)
 *   B: 실제 JPEG 코덱(jpeg-js)으로 생성 · 크기 · 거절(비이미지·가짜 JPEG·토큰 불일치·없는 객체)
 *   C: 상태 문서 + 공고 반영(교체·삭제·역순·중복·대량 paging·삭제 공고 제외·다른 사업장 무영향·옛 파생 정리·사업장 삭제)
 *   D: index 폐포 — 생성(클라 주입 제거 · 서버 값) · 수정 허용목록 거절 · 즉시 공개 · 예약 공개 · 파생 파일 삭제 callable 차단 · 트리거 무변경 읽기 0
 */
const {test} = require('node:test');
const assert = require('assert');
const crypto = require('crypto');
const jpeg = require('jpeg-js');
const T = require('../lib/business_image_thumb.js');
const {createFakeFirestore} = require('./consent_r4d_fakestore');
const {loadIndexClosure} = require('./auth_kakao_index_harness');

const BUCKET = 'alfit-89567.firebasestorage.app';
const H = 'https://firebasestorage.googleapis.com';
const url = (p, tok = 'tok-aaaaaaaa', bucket = BUCKET, extra = '') =>
  `${H}/v0/b/${bucket}/o/${encodeURIComponent(p)}?alt=media&token=${tok}${extra}`;

// ── 가짜 bucket(Admin SDK File 최소 동작) ──
function fakeBucket(nowMs) {
  const files = new Map();
  const calls = [];
  const nf = () => Object.assign(new Error('No such object'), {code: 404});
  const b = {
    name: BUCKET, files, calls,
    file: (p) => ({
      getMetadata: async () => { calls.push(['meta', p]); if (!files.has(p)) throw nf(); const f = files.get(p); return [Object.assign({size: String(f.data.length)}, f.meta)]; },
      download: async () => { calls.push(['dl', p]); if (b.onDownload) await b.onDownload(p); if (!files.has(p)) throw nf(); return [files.get(p).data]; },
      save: async (data, opts) => { calls.push(['save', p]); files.set(p, {data: Buffer.from(data), meta: Object.assign({timeCreated: new Date(nowMs()).toISOString()}, opts.metadata)}); },
      delete: async () => { calls.push(['del', p]); if (!files.has(p)) throw nf(); files.delete(p); },
    }),
    getFiles: async ({prefix}) => [[...files.keys()].filter((k) => k.startsWith(prefix)).map((k) => ({name: k, metadata: files.get(k).meta}))],
  };
  b.put = (p, data, meta) => files.set(p, {data, meta: Object.assign({timeCreated: new Date(nowMs()).toISOString()}, meta)});
  return b;
}
function makeJpeg(w, h, seed = 0) {
  const data = Buffer.alloc(w * h * 4);
  for (let y = 0; y < h; y++) for (let x = 0; x < w; x++) {
    const i = (y * w + x) * 4;
    data[i] = (x + seed) % 256; data[i + 1] = (y * 2 + seed) % 256; data[i + 2] = (seed * 7) % 256; data[i + 3] = 255;
  }
  return jpeg.encode({width: w, height: h, data}, 85).data;
}
const putSource = (bk, p, buf, tok = 'tok-aaaaaaaa', ct = 'image/jpeg') =>
  bk.put(p, buf, {contentType: ct, metadata: {firebaseStorageDownloadTokens: tok}});

// ══ A. URL 검증 ══
test('A1 정상 — businesses/{정확 id}/<타임스탬프>.jpg · 현재 bucket · 토큰', () => {
  const r = T.parseBusinessMainImageUrl(url('businesses/b1/1733100000000.jpg'), 'b1', BUCKET);
  assert.deepStrictEqual(r, {ok: true, path: 'businesses/b1/1733100000000.jpg', token: 'tok-aaaaaaaa'});
});
test('A2 거절 — 다른 사업장 · license · public 파생 · users · 외부 · http · 다른 bucket · 인코딩 우회 · png · 토큰 없음 · 경로 모양', () => {
  const cases = [
    [url('businesses/b2/1.jpg'), 'NOT_THIS_BUSINESS'],
    [url('businesses/b10/1.jpg'), 'NOT_THIS_BUSINESS'],
    [url('businesses/b1/license/1.jpg'), 'NOT_PUBLIC_IMAGE_PATH'],
    [url('businesses/b1/public/thumb256_ab.jpg'), 'NOT_PUBLIC_IMAGE_PATH'],
    [url('users/u1/idCard_1700000000000.jpg'), 'NOT_THIS_BUSINESS'],
    [url('users/u1/bankbook_1.jpg'), 'NOT_THIS_BUSINESS'],
    [url('contracts/c1/signature_employer.png'), 'NOT_THIS_BUSINESS'],
    [url('businesses/b1/../b2/1.jpg'), 'NOT_PUBLIC_IMAGE_PATH'],
    [`${H}/v0/b/${BUCKET}/o/businesses%252Fb1%252F1.jpg?alt=media&token=tok-aaaaaaaa`, 'NOT_THIS_BUSINESS'],
    [`${H}/v0/b/${BUCKET}/o/businesses%2Fb1%2F1%252Ejpg?alt=media&token=tok-aaaaaaaa`, 'BAD_FILE_NAME'],
    [`${H}/v0/b/${BUCKET}/o/businesses%2Fb1%2F%E0%A4%A.jpg?alt=media&token=tok-aaaaaaaa`, 'BAD_ENCODING'],
    [`${H}/v0/b/${BUCKET}/o/businesses/b1/1.jpg?alt=media&token=tok-aaaaaaaa`, 'BAD_PATH_SHAPE'],
    [url('businesses/b1/1.png'), 'UNSUPPORTED_FORMAT'],
    [url('businesses/b1/1.svg'), 'BAD_FILE_NAME'],
    [url('businesses/b1/1.jpg', ''), 'NO_TOKEN'],
    [url('businesses/b1/1.jpg', 'tok-aaaaaaaa', 'other-bucket.appspot.com'), 'WRONG_BUCKET'],
    [url('businesses/b1/1.jpg').replace('https:', 'http:'), 'NOT_HTTPS'],
    [url('businesses/b1/1.jpg').replace('firebasestorage.googleapis.com', 'evil.example.com'), 'BAD_HOST'],
    [url('businesses/b1/1.jpg').replace('firebasestorage.googleapis.com', 'firebasestorage.googleapis.com:8443'), 'BAD_HOST'],
    [url('businesses/b1/1.jpg').replace('alt=media', 'alt=json'), 'NOT_MEDIA_URL'],
    ['https://images.unsplash.com/photo-1.jpg', 'BAD_HOST'],
    ['not a url', 'BAD_URL'],
    [12345, 'NOT_STRING'],
    ['', 'NOT_STRING'],
    ['https://' + 'a'.repeat(2050), 'TOO_LONG'],
  ];
  for (const [u, reason] of cases) {
    assert.deepStrictEqual(T.parseBusinessMainImageUrl(u, 'b1', BUCKET), {ok: false, reason}, String(u).slice(0, 120));
  }
  assert.strictEqual(T.parseBusinessMainImageUrl(url('businesses/b1/1.jpg'), 'b1/x', BUCKET).reason, 'BAD_BUSINESS_ID');
});

// ══ B. 생성 ══
test('B1 실제 JPEG 1920×1080 → 256×256 정사각 JPEG(q75) · 파생 경로 = businesses/b1/public/thumb256_<sha>.jpg · 토큰 URL', async () => {
  const bk = fakeBucket(() => 0);
  const src = makeJpeg(1920, 1080, 3);
  putSource(bk, 'businesses/b1/1.jpg', src);
  const r = await T.buildBusinessThumb(bk, T.defaultThumbCodec(), 'b1', url('businesses/b1/1.jpg'));
  assert.strictEqual(r.status, 'ready', JSON.stringify(r));
  const sha = crypto.createHash('sha256').update(src).digest('hex').slice(0, 20);
  assert.strictEqual(r.thumbPath, `businesses/b1/public/thumb256_${sha}.jpg`);
  const saved = bk.files.get(r.thumbPath);
  const dec = jpeg.decode(saved.data, {useTArray: true});
  assert.deepStrictEqual([dec.width, dec.height, r.width, r.height], [256, 256, 256, 256]);
  assert.ok(saved.data.length < 40 * 1024 && saved.data.length === r.bytes, `bytes=${saved.data.length}`);
  assert.strictEqual(saved.meta.contentType, 'image/jpeg');
  assert.strictEqual(saved.meta.cacheControl, 'public, max-age=604800');
  const tok = saved.meta.metadata.firebaseStorageDownloadTokens;
  assert.strictEqual(r.thumbUrl, `${H}/v0/b/${BUCKET}/o/${encodeURIComponent(r.thumbPath)}?alt=media&token=${tok}`);
  assert.strictEqual(saved.meta.metadata.alfitSourcePath, 'businesses/b1/1.jpg');
  console.log(`# B1 thumb bytes=${saved.data.length} (source ${src.length})`);
});
test('B2 작은 원본(100×60) → 60×60(확대 0) · 가운데 자르기 색 평균', async () => {
  const sq = T.cropResizeSquare({width: 4, height: 2, data: new Uint8Array([
    0, 0, 0, 255, 100, 0, 0, 255, 200, 0, 0, 255, 50, 0, 0, 255,
    0, 0, 0, 255, 100, 0, 0, 255, 200, 0, 0, 255, 50, 0, 0, 255])}, 256);
  assert.deepStrictEqual([sq.width, sq.height, sq.data[0], sq.data[4]], [2, 2, 100, 200]);
  const bk = fakeBucket(() => 0);
  putSource(bk, 'businesses/b1/2.jpg', makeJpeg(100, 60));
  const r = await T.buildBusinessThumb(bk, T.defaultThumbCodec(), 'b1', url('businesses/b1/2.jpg'));
  assert.deepStrictEqual([r.status, r.width, r.height], ['ready', 60, 60]);
});
test('B3 거절 — 없는 객체 · 비이미지 content-type · image/jpeg 인데 PNG/HTML 바이트 · 토큰 불일치 · 너무 큼 · 너무 작음 · 깨진 JPEG', async () => {
  const bk = fakeBucket(() => 0);
  const codec = T.defaultThumbCodec();
  const go = (p, tok) => T.buildBusinessThumb(bk, codec, 'b1', url(p, tok));
  assert.strictEqual((await go('businesses/b1/none.jpg')).reason, 'OBJECT_MISSING');
  putSource(bk, 'businesses/b1/t.jpg', Buffer.from('hello'), 'tok-aaaaaaaa', 'text/html');
  assert.strictEqual((await go('businesses/b1/t.jpg')).reason, 'BAD_CONTENT_TYPE');
  putSource(bk, 'businesses/b1/p.jpg', Buffer.from([0x89, 0x50, 0x4E, 0x47, 1, 2, 3, 4]));
  assert.strictEqual((await go('businesses/b1/p.jpg')).reason, 'NOT_JPEG');
  putSource(bk, 'businesses/b1/h.jpg', Buffer.from('<html><script>alert(1)</script></html>'));
  assert.strictEqual((await go('businesses/b1/h.jpg')).reason, 'NOT_JPEG');
  putSource(bk, 'businesses/b1/k.jpg', makeJpeg(64, 64), 'tok-bbbbbbbb');
  assert.strictEqual((await go('businesses/b1/k.jpg', 'tok-aaaaaaaa')).reason, 'TOKEN_MISMATCH');
  bk.put('businesses/b1/big.jpg', Buffer.alloc(10), {contentType: 'image/jpeg', size: String(7 * 1024 * 1024),
    metadata: {firebaseStorageDownloadTokens: 'tok-aaaaaaaa'}});
  assert.strictEqual((await go('businesses/b1/big.jpg')).reason, 'BAD_SIZE');
  putSource(bk, 'businesses/b1/s.jpg', makeJpeg(16, 16));
  assert.strictEqual((await go('businesses/b1/s.jpg')).reason, 'TOO_SMALL');
  putSource(bk, 'businesses/b1/x.jpg', Buffer.concat([Buffer.from([0xFF, 0xD8, 0xFF, 0xE0]), Buffer.alloc(200, 7)]));
  assert.strictEqual((await go('businesses/b1/x.jpg')).reason, 'DECODE_FAILED');
  assert.ok(![...bk.files.keys()].some((k) => k.includes('/public/')), '거절은 파생 파일 0');
});
test('B4 같은 원본 재처리 = 같은 파생 경로·토큰(다시 쓰지 않음)', async () => {
  const bk = fakeBucket(() => 0);
  putSource(bk, 'businesses/b1/1.jpg', makeJpeg(300, 300));
  const a = await T.buildBusinessThumb(bk, T.defaultThumbCodec(), 'b1', url('businesses/b1/1.jpg'));
  const saves = bk.calls.filter((c) => c[0] === 'save').length;
  const b = await T.buildBusinessThumb(bk, T.defaultThumbCodec(), 'b1', url('businesses/b1/1.jpg'));
  assert.strictEqual(b.thumbUrl, a.thumbUrl);
  assert.strictEqual(bk.calls.filter((c) => c[0] === 'save').length, saves);
});

// ══ C. 상태 + 공고 반영 ══
let NOW = Date.UTC(2026, 11, 2, 3, 0);
const F = createFakeFirestore({now: () => NOW});
function deps(bk, o = {}) {
  return Object.assign({db: F.db, bucket: bk, codec: T.defaultThumbCodec(), deleteSentinel: F.FieldValue.delete(),
    serverTimestamp: F.FieldValue.serverTimestamp(), nowMs: () => NOW}, o);
}
function cBase(nTos = 3) {
  F.reset(); NOW = Date.UTC(2026, 11, 2, 3, 0);
  const bk = fakeBucket(() => NOW);
  putSource(bk, 'businesses/b1/1.jpg', makeJpeg(800, 600, 1));
  putSource(bk, 'businesses/b1/2.jpg', makeJpeg(800, 600, 2));
  putSource(bk, 'businesses/b2/9.jpg', makeJpeg(800, 600, 9));
  F.put('businesses/b1', {name: 'b1', mainImageUrl: url('businesses/b1/1.jpg')});
  F.put('businesses/b2', {name: 'b2', mainImageUrl: url('businesses/b2/9.jpg')});
  for (let i = 0; i < nTos; i++) F.put(`tos/t${i}`, {businessId: 'b1', title: 't' + i, status: i === 0 ? 'DRAFT' : 'ACTIVE'});
  F.put('tos/tdel', {businessId: 'b1', isDeleted: true, status: 'DRAFT'});
  F.put('tos/o1', {businessId: 'b2', status: 'ACTIVE'});
  return bk;
}
const st = (id = 'b1') => F.get(`business_public_images/${id}`);

test('C1 생성 — 상태 v1 ready · 같은 사업장 공고 전부(초안 포함) 스냅샷 · 삭제 공고·다른 사업장 무변경', async () => {
  const bk = cBase();
  const r = await T.syncBusinessPublicImage(deps(bk), 'b1');
  assert.deepStrictEqual([r.action, r.status, r.version, r.tosUpdated, r.tosScanned], ['written', 'ready', 1, 3, 4]);
  const s = st();
  assert.deepStrictEqual([s.status, s.version, s.sourcePath, s.width], ['ready', 1, 'businesses/b1/1.jpg', 256]);
  for (const id of ['t0', 't1', 't2']) {
    const t = F.get(`tos/${id}`);
    assert.deepStrictEqual([t.businessImageThumbnailUrl, t.businessImageSourcePath, t.businessImageVersion], [s.thumbUrl, 'businesses/b1/1.jpg', 1]);
  }
  assert.strictEqual(F.get('tos/tdel').businessImageThumbnailUrl, undefined);
  assert.strictEqual(F.get('tos/o1').businessImageThumbnailUrl, undefined);
  assert.ok(s.thumbPath.startsWith('businesses/b1/public/thumb256_') && s.thumbUrl.includes(encodeURIComponent(s.thumbPath)));
});
test('C2 중복 이벤트 — 같은 원본이면 version 그대로 · 공고 쓰기 0 · 파생 저장 0', async () => {
  const bk = cBase();
  await T.syncBusinessPublicImage(deps(bk), 'b1');
  const saves = bk.calls.filter((c) => c[0] === 'save').length;
  const r = await T.syncBusinessPublicImage(deps(bk), 'b1');
  assert.deepStrictEqual([r.action, r.version, r.tosUpdated], ['unchanged', 1, 0]);
  const r2 = await T.syncBusinessPublicImage(deps(bk), 'b1', {force: true}); // backfill force 도 같은 결과면 version 유지
  assert.deepStrictEqual([r2.version, r2.tosUpdated], [1, 0]);
  assert.strictEqual(bk.calls.filter((c) => c[0] === 'save').length, saves);
});
test('C3 교체 — v2 새 썸네일로 공고 반영 · 옛 파생은 유예(10분) 지난 뒤 다음 정리에서 삭제 · 새 파일 보존', async () => {
  const bk = cBase();
  await T.syncBusinessPublicImage(deps(bk), 'b1');
  const old = st().thumbPath;
  F.put('businesses/b1', {name: 'b1', mainImageUrl: url('businesses/b1/2.jpg')});
  NOW += 60 * 1000;
  const r = await T.syncBusinessPublicImage(deps(bk), 'b1');
  const s = st();
  assert.deepStrictEqual([r.version, r.tosUpdated, s.sourcePath], [2, 3, 'businesses/b1/2.jpg']);
  assert.notStrictEqual(s.thumbPath, old);
  assert.strictEqual(F.get('tos/t1').businessImageThumbnailUrl, s.thumbUrl);
  assert.ok(bk.files.has(old), '유예 안 — 옛 파일 보존(진행 중 생성 보호)');
  NOW += 11 * 60 * 1000;
  F.put('businesses/b1', {name: 'b1', mainImageUrl: url('businesses/b1/2.jpg') + ' '}); // 공백만 — 같은 키
  const r3 = await T.syncBusinessPublicImage(deps(bk), 'b1', {force: true});
  assert.strictEqual(r3.gcDeleted, 1);
  assert.ok(!bk.files.has(old) && bk.files.has(s.thumbPath));
  assert.ok(bk.files.has('businesses/b1/1.jpg') && bk.files.has('businesses/b1/2.jpg'), '원본은 지우지 않는다');
});
test('C4 대표사진 삭제 — 상태 none · 공고 URL/원본 경로 필드 삭제(version 유지)', async () => {
  const bk = cBase();
  await T.syncBusinessPublicImage(deps(bk), 'b1');
  F.put('businesses/b1', {name: 'b1'});
  const r = await T.syncBusinessPublicImage(deps(bk), 'b1');
  assert.deepStrictEqual([r.status, r.version, r.tosUpdated], ['none', 2, 3]);
  const t = F.get('tos/t1');
  assert.deepStrictEqual([t.businessImageThumbnailUrl, t.businessImageSourcePath, t.businessImageVersion], [undefined, undefined, 2]);
});
test('C5 다른 사업장 사진·license·외부 URL 주입 — rejected · 공고에 URL 0(자리표시) · 다른 사업장 파일 무변경', async () => {
  for (const [u, reason] of [[url('businesses/b2/9.jpg'), 'NOT_THIS_BUSINESS'],
    [url('businesses/b1/license/1.jpg'), 'NOT_PUBLIC_IMAGE_PATH'],
    ['https://cdn.example.com/a.jpg', 'BAD_HOST']]) {
    const bk = cBase();
    F.put('businesses/b1', {name: 'b1', mainImageUrl: u});
    const r = await T.syncBusinessPublicImage(deps(bk), 'b1');
    assert.deepStrictEqual([r.status, r.reason], ['rejected', reason]);
    assert.strictEqual(F.get('tos/t1').businessImageThumbnailUrl, undefined);
    assert.strictEqual(F.get('tos/t1').businessImageVersion, 1);
    assert.ok(bk.files.has('businesses/b2/9.jpg'));
    assert.ok(![...bk.files.keys()].some((k) => k.includes('/public/')));
  }
});
test('C6 처리 중 사진이 바뀜(역순) — stale · 상태·공고 쓰기 0 · 뒤 이벤트가 최신으로 수렴', async () => {
  const bk = cBase();
  bk.onDownload = async (p) => {
    if (p === 'businesses/b1/1.jpg') F.put('businesses/b1', {name: 'b1', mainImageUrl: url('businesses/b1/2.jpg')});
  };
  const r = await T.syncBusinessPublicImage(deps(bk), 'b1');
  assert.strictEqual(r.action, 'stale');
  assert.strictEqual(st(), undefined);
  assert.strictEqual(F.get('tos/t1').businessImageVersion, undefined);
  bk.onDownload = null;
  const r2 = await T.syncBusinessPublicImage(deps(bk), 'b1');
  assert.deepStrictEqual([r2.action, st().sourcePath, F.get('tos/t1').businessImageSourcePath], ['written', 'businesses/b1/2.jpg', 'businesses/b1/2.jpg']);
});
test('C7 옛 이벤트 재실행 — 지금 문서 값으로만 처리(옛 버전으로 되돌림 0)', async () => {
  const bk = cBase();
  await T.syncBusinessPublicImage(deps(bk), 'b1'); // v1 = 1.jpg
  F.put('businesses/b1', {name: 'b1', mainImageUrl: url('businesses/b1/2.jpg')});
  await T.syncBusinessPublicImage(deps(bk), 'b1'); // v2 = 2.jpg
  const r = await T.syncBusinessPublicImage(deps(bk), 'b1'); // 1.jpg 때 이벤트의 늦은 재시도
  assert.deepStrictEqual([r.action, r.version, F.get('tos/t2').businessImageSourcePath], ['unchanged', 2, 'businesses/b1/2.jpg']);
});
test('C8 대량 공고 paging(250건 · 쪽 100) — 전부 반영 · 거래당 공고 ≤100', async () => {
  const bk = cBase(250);
  F.clearLog && F.clearLog();
  const r = await T.syncBusinessPublicImage(deps(bk, {pageSize: 100}), 'b1');
  assert.deepStrictEqual([r.tosUpdated, r.tosScanned], [250, 251]);
  for (let i = 0; i < 250; i += 37) assert.strictEqual(F.get(`tos/t${i}`).businessImageVersion, 1);
  const maxPerTx = Math.max(...F.W.commits.map((c) => (c.writes || c).filter ? (c.writes || c).filter((w) => String(w.path || '').startsWith('tos/')).length : 0));
  assert.ok(maxPerTx <= 100, `maxPerTx=${maxPerTx}`);
});
test('C9 일시 오류(메타데이터 읽기 실패) — failed(재시도) · 다음 실행이 다시 만든다', async () => {
  const bk = cBase();
  const real = bk.file;
  bk.file = (p) => Object.assign(real(p), p === 'businesses/b1/1.jpg' ? {getMetadata: async () => { throw Object.assign(new Error('503'), {code: 503}); }} : {});
  const r = await T.syncBusinessPublicImage(deps(bk), 'b1');
  assert.deepStrictEqual([r.status, r.reason], ['failed', 'METADATA_ERROR']);
  assert.strictEqual(F.get('tos/t1').businessImageThumbnailUrl, undefined);
  bk.file = real;
  const r2 = await T.syncBusinessPublicImage(deps(bk), 'b1');
  assert.deepStrictEqual([r2.status, r2.version], ['ready', 2]);
  assert.ok(F.get('tos/t1').businessImageThumbnailUrl);
});
test('C10 사업장 삭제 — 그 사업장 public/ 파생 전부·상태 문서 삭제 · 원본·다른 사업장 파생 무변경', async () => {
  const bk = cBase();
  await T.syncBusinessPublicImage(deps(bk), 'b1');
  await T.syncBusinessPublicImage(deps(bk), 'b2');
  const b2thumb = st('b2').thumbPath;
  F.db.collection('businesses').doc('b1').delete && await F.db.collection('businesses').doc('b1').delete();
  const r = await T.syncBusinessPublicImage(deps(bk), 'b1');
  assert.deepStrictEqual([r.action, r.gcDeleted], ['business_deleted', 1]);
  assert.strictEqual(st('b1'), undefined);
  assert.ok(bk.files.has(b2thumb) && bk.files.has('businesses/b1/1.jpg'));
  assert.ok(![...bk.files.keys()].some((k) => k.startsWith('businesses/b1/public/')));
});

// ══ D. index 폐포 ══
class HttpsError extends Error { constructor(c, m, d) { super(m); this.code = c; this.details = d; } }
const RealDate = Date;
class FakeDate extends RealDate {
  constructor(...a) { if (a.length === 0) super(NOW); else super(...a); }
  static now() { return NOW; }
  static [Symbol.hasInstance](v) { return v instanceof RealDate; }
}
const Q = {}; for (const k of ['log', 'info', 'warn', 'error', 'debug']) Q[k] = () => {};
const {exports: X} = loadIndexClosure(['callableCreateTO', 'callableUpdateTO', 'callablePublishTO', 'processScheduledPublish',
  'callableDeleteBusinessImage', 'onBusinessMainImageWritten'], F, {HttpsError, console: Q, Date: FakeDate});
{
  const fvFn = function FieldValue() {};
  for (const k of Object.keys(F.FieldValue)) fvFn[k] = F.FieldValue[k];
  Object.defineProperty(fvFn, Symbol.hasInstance, {value: (v) => F.isFV(v)});
  F.FV.prototype.isEqual = function(o) { return F.isFV(o) && o.kind === this.kind && JSON.stringify(this.args) === JSON.stringify(o.args); };
  F.admin.firestore.FieldValue = fvFn;
}
const STORE_DEL = [];
F.admin.storage = () => ({bucket: () => ({name: BUCKET, file: (p) => ({
  exists: async () => [String(p).startsWith('businesses/b1/license/')],
  delete: async () => { STORE_DEL.push(p); },
})})});
const Ts = F.Ts;
const DAY = 86400000;
const POL = {earlyWindow: 30, earlyArrivalUnit: 30, lateGrace: 5, lateUnit: 30, lateWindow: 30, overtimeUnit: 10, earlyLeaveUnit: 30};
const READY = {status: 'ready', version: 4, sourceKey: 'k', sourcePath: 'businesses/b1/1.jpg', thumbPath: 'businesses/b1/public/thumb256_x.jpg',
  thumbUrl: url('businesses/b1/public/thumb256_x.jpg', 'tok-thumb-1')};
function dBase(state = READY) {
  F.reset(); NOW = RealDate.UTC(2026, 10, 21, 3, 0); STORE_DEL.length = 0;
  F.put('users/own1', {role: 'BUSINESS_ADMIN', accountStatus: 'active', sealBase64: 'U0VBTA=='});
  F.put('users/sa1', {role: 'SUPER_ADMIN', accountStatus: 'active'});
  F.put('businesses/b1', {name: 'b', ownerId: 'own1', adminIds: ['own1'], isApproved: true, city: '서울',
    businessLicenseImageUrl: url('businesses/b1/license/a.jpg'),
    attendanceRules: Object.assign({policySource: 'ALFIT_DEFAULT'}, POL),
    attendancePolicyConfirmation: Object.assign({confirmedAt: new Ts(RealDate.UTC(2026, 9, 1)), confirmedBy: 'own1', actorRole: 'business_admin'}, POL)});
  F.put('businesses/b1/contract_templates/k1', {templateType: 'daily'});
  if (state) F.put('business_public_images/b1', state);
}
const WDS = [{workType: '포장', startTime: '09:00', endTime: '18:00', requiredCount: 2, wage: 12000, wageType: 'hourly',
  payScheduleType: 'monthly', payScheduleDay: 10}];
const CONTRACT = (o = {}) => Object.assign({businessId: 'b1', creatorUID: 'sa1', type: 'contract', title: '장기', description: 'a',
  postingDurationDays: 7, workDetails: WDS,
  // 구 앱·위조 클라가 실어 보낸 사진 필드 — 저장되면 안 된다
  businessImageThumbnailUrl: 'https://evil.example.com/x.jpg', businessImageSourcePath: 'users/u1/idCard_1.jpg', businessImageVersion: 999}, o);
const createTO = (toData) => X.callableCreateTO({auth: {uid: 'sa1', token: {}}, data: {toData}});
const imgOf = (t) => [t.businessImageThumbnailUrl, t.businessImageSourcePath, t.businessImageVersion];

test('D1 생성(초안·즉시·예약) — 클라 주입 사진 필드 제거 · 사업장 상태(서버) 값만 저장', async () => {
  for (const mode of ['draft', 'immediate', 'scheduled', 'deferred']) {
    dBase();
    const extra = mode === 'scheduled' ? {publishAt: NOW + DAY} : {};
    const r = await createTO(CONTRACT(Object.assign({publishMode: mode}, extra)));
    assert.deepStrictEqual(imgOf(F.get(`tos/${r.toId}`)), [READY.thumbUrl, READY.sourcePath, 4], mode);
  }
});
test('D2 생성 — 상태 없음/사진 없음(none)/거절 → URL 0(자리표시) · 클라 값 0', async () => {
  dBase(null);
  let r = await createTO(CONTRACT({publishMode: 'draft'}));
  assert.deepStrictEqual(imgOf(F.get(`tos/${r.toId}`)), [undefined, undefined, undefined]);
  dBase({status: 'rejected', reason: 'NOT_THIS_BUSINESS', version: 2, thumbUrl: null, sourcePath: null});
  r = await createTO(CONTRACT({publishMode: 'immediate'}));
  assert.deepStrictEqual(imgOf(F.get(`tos/${r.toId}`)), [undefined, undefined, 2]);
});
test('D3 생성 거래가 상태 문서를 거래 안에서 읽는다(사진 교체 경합 → 옛 버전 0)', async () => {
  dBase();
  const before = F.W.reads.length;
  await createTO(CONTRACT({publishMode: 'immediate'}));
  const txReads = F.W.reads.slice(before).filter((x) => x.path === 'business_public_images/b1');
  assert.ok(txReads.length >= 1 && txReads.every((x) => x.tx != null), JSON.stringify(txReads));
});
test('D4 수정 — 사진 필드는 허용 목록 밖(TO_FIELD_NOT_ALLOWED)', async () => {
  dBase();
  F.put('tos/t1', {businessId: 'b1', creatorUID: 'own1', type: 'contract', status: 'DRAFT', isPublished: false, publishMode: 'draft',
    postingDurationDays: 7, title: '장기', description: 'a', editRevision: 1, workDetails: WDS, createdAt: new Ts(NOW - DAY)});
  for (const k of ['businessImageThumbnailUrl', 'businessImageSourcePath', 'businessImageVersion']) {
    let e = null;
    try {
      await X.callableUpdateTO({auth: {uid: 'own1', token: {}}, data: {toId: 't1', updates: {[k]: 'x'}, expectedEditRevision: 1}});
    } catch (x) { e = x; }
    assert.ok(e && e.details && e.details.code === 'TO_FIELD_NOT_ALLOWED' && e.details.field === k, String(e && e.message));
  }
  assert.strictEqual(F.get('tos/t1').businessImageThumbnailUrl, undefined);
});
test('D5 즉시 공개 — 반영이 빠진 옛 초안도 공개 때 최신 상태로 맞춘다 · 상태 none 이면 URL 삭제', async () => {
  dBase();
  F.put('tos/t1', {businessId: 'b1', creatorUID: 'own1', type: 'contract', status: 'DRAFT', isPublished: false, publishMode: 'draft',
    postingDurationDays: 7, title: '장기', description: 'a', editRevision: 1, workDetails: WDS, createdAt: new Ts(NOW - DAY)});
  await X.callablePublishTO({auth: {uid: 'sa1', token: {}}, data: {toId: 't1'}});
  assert.deepStrictEqual(imgOf(F.get('tos/t1')), [READY.thumbUrl, READY.sourcePath, 4]);
  dBase({status: 'none', version: 5, thumbUrl: null, sourcePath: null});
  F.put('tos/t1', {businessId: 'b1', creatorUID: 'own1', type: 'contract', status: 'DRAFT', isPublished: false, publishMode: 'draft',
    postingDurationDays: 7, title: '장기', description: 'a', editRevision: 1, workDetails: WDS, createdAt: new Ts(NOW - DAY),
    businessImageThumbnailUrl: READY.thumbUrl, businessImageSourcePath: READY.sourcePath, businessImageVersion: 4});
  await X.callablePublishTO({auth: {uid: 'sa1', token: {}}, data: {toId: 't1'}});
  assert.deepStrictEqual(imgOf(F.get('tos/t1')), [undefined, undefined, 5]);
});
test('D6 예약 공개 스케줄러 — 공개되는 공고에 사업장 상태 반영 · 상태 문서 없으면 기존 필드 그대로', async () => {
  dBase();
  F.put('tos/t1', {businessId: 'b1', creatorUID: 'own1', type: 'contract', status: 'SCHEDULED', isPublished: false, publishMode: 'scheduled',
    publishAt: new Ts(NOW - 60000), postingDurationDays: 7, postingExpiryDate: new Ts(NOW + 7 * DAY), title: '장기', description: 'a',
    editRevision: 1, workDetails: WDS, createdAt: new Ts(NOW - DAY), totalConfirmed: 0, totalPending: 0});
  await X.processScheduledPublish(new Ts(NOW));
  const t = F.get('tos/t1');
  assert.strictEqual(t.status, 'ACTIVE', String(t.publishBlockedReason));
  assert.deepStrictEqual(imgOf(t), [READY.thumbUrl, READY.sourcePath, 4]);
  dBase(null);
  F.put('tos/t2', {businessId: 'b1', creatorUID: 'own1', type: 'contract', status: 'SCHEDULED', isPublished: false, publishMode: 'scheduled',
    publishAt: new Ts(NOW - 60000), postingDurationDays: 7, postingExpiryDate: new Ts(NOW + 7 * DAY), title: '장기', description: 'a',
    editRevision: 1, workDetails: WDS, createdAt: new Ts(NOW - DAY), totalConfirmed: 0, totalPending: 0});
  await X.processScheduledPublish(new Ts(NOW));
  assert.deepStrictEqual([F.get('tos/t2').status, ...imgOf(F.get('tos/t2'))], ['ACTIVE', undefined, undefined, undefined]);
});
test('D7 사진 삭제 callable — 서버 파생(public/) 경로는 지우지 않는다(성공+skipped) · 일반 사진은 그대로 삭제', async () => {
  dBase();
  const r = await X.callableDeleteBusinessImage({auth: {uid: 'own1', token: {}}, data: {imageUrl: READY.thumbUrl}});
  assert.deepStrictEqual([r.success, r.skipped, STORE_DEL.length], [true, 'SERVER_DERIVED_THUMB', 0]);
  const r2 = await X.callableDeleteBusinessImage({auth: {uid: 'own1', token: {}}, data: {imageUrl: url('businesses/b1/7.jpg')}});
  assert.deepStrictEqual([r2.success, STORE_DEL], [true, ['businesses/b1/7.jpg']]);
});
test('D8 트리거 — 대표사진 키가 같은 사업장 수정은 읽기 0 · 사진 없는 신규 사업장도 0', async () => {
  dBase();
  const before = F.W.reads.length;
  const ev = (b, a) => ({data: {before: {data: () => b}, after: {data: () => a}}, params: {businessId: 'b1'}, time: new RealDate(NOW).toISOString()});
  await X.onBusinessMainImageWritten(ev({name: 'a', mainImageUrl: 'u'}, {name: 'b', mainImageUrl: 'u '}));
  await X.onBusinessMainImageWritten(ev(undefined, {name: 'b'}));
  await X.onBusinessMainImageWritten(ev(undefined, undefined));
  assert.strictEqual(F.W.reads.length, before);
  // 1시간 지난 재시도 — 처리 0
  await X.onBusinessMainImageWritten(Object.assign(ev({mainImageUrl: 'a'}, {mainImageUrl: 'b'}), {time: new RealDate(NOW - 2 * 3600 * 1000).toISOString()}));
  assert.strictEqual(F.W.reads.length, before);
});
