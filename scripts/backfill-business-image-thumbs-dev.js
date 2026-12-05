#!/usr/bin/env node
/**
 * [IMG1 · 판정302 §6] 사업장 대표사진 썸네일 + 공고 스냅샷 backfill — DEV 전용 · 기본 dry-run.
 *
 *   배포된 onBusinessMainImageWritten 은 **앞으로의** 대표사진 변경만 처리한다. 이 스크립트는 그 전에 이미
 *   mainImageUrl 이 있던 사업장에 같은 서버 함수(functions/lib/business_image_thumb.js · syncBusinessPublicImage)를
 *   한 번 돌려 상태 문서·썸네일·공고 스냅샷을 만든다. 검증 규칙·경로·version 은 트리거와 한 코드다.
 *
 *   dry-run(기본): 쓰기 0. 사업장마다 mainImageUrl 형식 판정 + Storage 메타데이터(존재·형식·크기·토큰) 읽기만 하고
 *                  '썸네일 가능 / 거절 이유' 와 공고 수를 집계한다(디코드·생성·Firestore 쓰기 0).
 *   --execute    : 사업장마다 syncBusinessPublicImage(force=--force). 썸네일 생성·상태 문서·공고 반영·옛 파생 정리.
 *   --business <id> : 한 사업장만. --limit <n> : 앞에서 n 개 사업장만.
 *
 *   node functions 빌드 뒤(npm --prefix functions run build):
 *     node scripts/backfill-business-image-thumbs-dev.js --project alfit-89567
 *     node scripts/backfill-business-image-thumbs-dev.js --project alfit-89567 --execute [--business X] [--limit 5]
 *   인증 = gcloud ADC(조정자 계정). 다른 프로젝트 이름이면 즉시 중단.
 */
'use strict';
const path = require('path');

const EXPECTED_DEV_PROJECT = 'alfit-89567';
const DEV_BUCKET = 'alfit-89567.firebasestorage.app';
const argv = process.argv.slice(2);
const arg = (k) => { const i = argv.indexOf(k); return i >= 0 ? argv[i + 1] : null; };
const projectId = arg('--project');
const EXECUTE = argv.includes('--execute');
const FORCE = argv.includes('--force');
const ONLY = arg('--business');
const LIMIT = arg('--limit') ? Number(arg('--limit')) : Infinity;

if (projectId !== EXPECTED_DEV_PROJECT) {
  console.error(`이 스크립트는 DEV 전용입니다. --project ${EXPECTED_DEV_PROJECT}`);
  process.exit(2);
}

const FN = path.join(__dirname, '..', 'functions');
const admin = require(path.join(FN, 'node_modules', 'firebase-admin'));
const T = require(path.join(FN, 'lib', 'business_image_thumb.js'));
if (!admin.apps.length) admin.initializeApp({projectId, storageBucket: DEV_BUCKET});
const db = admin.firestore();
const bucket = admin.storage().bucket();

async function dryCheck(bizId, url) {
  const p = T.parseBusinessMainImageUrl(url, bizId, bucket.name);
  if (!p.ok) return p.reason;
  try {
    const [m] = await bucket.file(p.path).getMetadata();
    if (!/^image\/jpe?g$/i.test(String(m.contentType || ''))) return 'BAD_CONTENT_TYPE';
    const size = Number(m.size);
    if (!(size > 0 && size <= T.BIZ_SOURCE_MAX_BYTES)) return 'BAD_SIZE';
    const toks = String((m.metadata || {}).firebaseStorageDownloadTokens || '').split(',').map((s) => s.trim());
    if (!toks.includes(p.token)) return 'TOKEN_MISMATCH';
    return 'OK_CANDIDATE';
  } catch (e) {
    return e && e.code === 404 ? 'OBJECT_MISSING' : 'METADATA_ERROR';
  }
}

async function main() {
  console.log('IMG1 사업장 대표사진 썸네일 backfill');
  console.log(`  project : ${projectId} · bucket ${bucket.name}`);
  console.log(`  mode    : ${EXECUTE ? 'execute' + (FORCE ? ' (force)' : '') : 'dry-run (--execute 로 실제 반영)'}`);
  const docs = ONLY ? [await db.collection('businesses').doc(ONLY).get()].filter((d) => d.exists) :
    (await db.collection('businesses').get()).docs;
  const tally = {};
  let n = 0; let tosTotal = 0; let tosUpdated = 0;
  for (const d of docs) {
    if (n >= LIMIT) break;
    n++;
    const url = d.get('mainImageUrl');
    const hasUrl = typeof url === 'string' && url.trim() !== '';
    const tosCount = (await db.collection('tos').where('businessId', '==', d.id).count().get()).data().count;
    tosTotal += tosCount;
    if (!EXECUTE) {
      const verdict = hasUrl ? await dryCheck(d.id, url.trim()) : 'NO_IMAGE';
      tally[verdict] = (tally[verdict] || 0) + 1;
      console.log(`  ${d.id}\t${verdict}\ttos=${tosCount}`);
      continue;
    }
    const r = await T.syncBusinessPublicImage({
      db, bucket, codec: T.defaultThumbCodec(),
      deleteSentinel: admin.firestore.FieldValue.delete(),
      serverTimestamp: admin.firestore.FieldValue.serverTimestamp(),
      nowMs: () => Date.now(), log: (m) => console.log('    ' + m),
    }, d.id, {force: FORCE});
    const key = `${r.status || '-'}${r.reason ? ':' + r.reason : ''}`;
    tally[key] = (tally[key] || 0) + 1;
    tosUpdated += r.tosUpdated;
    console.log(`  ${d.id}\t${r.action}\t${key}\tv=${r.version ?? '-'}\ttos=${r.tosUpdated}/${r.tosScanned}\tgc=${r.gcDeleted}`);
  }
  console.log('\n  집계');
  console.log(`    사업장 ${n} · 공고 ${tosTotal}` + (EXECUTE ? ` · 공고 반영 ${tosUpdated}` : ''));
  for (const [k, v] of Object.entries(tally).sort()) console.log(`    ${k}\t${v}`);
}

main().then(() => process.exit(0), (e) => { console.error(e); process.exit(1); });
