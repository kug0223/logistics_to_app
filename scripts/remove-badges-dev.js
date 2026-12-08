#!/usr/bin/env node
/**
 * [BADGE2 · 2026-12-08] DEV 배지 데이터 정리 — 대표 「신뢰도 배지데이터완전히 지우고」.
 *
 * 배지 기능은 BADGE1 에서 화면을, BADGE2 에서 앱 모델(UserModel.badges)과 서버 조회 allowlist 를 걷었다.
 * 이 스크립트는 DEV 에 남은 데이터만 지운다.
 *   1) `badges` 컬렉션의 모든 문서(하위 컬렉션이 있으면 그 문서는 recursiveDelete)
 *   2) `users` 문서의 `badges` 필드(빈 배열 포함 — 옛 앱 toMap 이 `badges: []` 를 썼을 수 있다)
 *
 * 출력은 합계 수만 낸다. uid · 이름 · 배지 id 는 출력하지 않는다.
 *
 *   node scripts/remove-badges-dev.js --project alfit-89567             (dry-run · 세기만)
 *   node scripts/remove-badges-dev.js --project alfit-89567 --execute   (실제 삭제)
 */
'use strict';

const EXPECTED_DEV_PROJECT = 'alfit-89567';
const BATCH_LIMIT = 400;
const USERS_PAGE = 500;

/** 인자 해석(순수). */
function parseArgs(argv) {
  const i = argv.indexOf('--project');
  return {
    projectId: i >= 0 ? (argv[i + 1] ?? null) : null,
    execute: argv.includes('--execute'),
  };
}

/** DEV 프로젝트만 허용(순수). */
function isAllowedProject(projectId) {
  return projectId === EXPECTED_DEV_PROJECT;
}

/** 배열을 size 이하 묶음으로 나눈다(순수). */
function chunk(arr, size = BATCH_LIMIT) {
  if (!(size > 0 && size <= BATCH_LIMIT)) throw new Error(`size 는 1..${BATCH_LIMIT}`);
  const out = [];
  for (let i = 0; i < arr.length; i += size) out.push(arr.slice(i, i + size));
  return out;
}

/** 문서 데이터에 badges 키가 있는가(값이 빈 배열·null 이어도 있음으로 센다 · 순수). */
function hasBadgesField(data) {
  return data != null && Object.prototype.hasOwnProperty.call(data, 'badges');
}

async function run({projectId, execute}) {
  // 가드를 지난 뒤에만 Admin SDK 를 연다 — 시험이 이 모듈을 불러도 자격 증명 경로를 타지 않는다.
  const {db, admin} = require('./r7-fixture-lib');
  const log = (...a) => console.log(...a);

  log('BADGE2 배지 데이터 정리');
  log(`  project : ${projectId}`);
  log(`  mode    : ${execute ? 'execute' : 'dry-run (--execute 로 실제 반영)'}`);

  // 1) badges 컬렉션
  const badgeSnap = await db.collection('badges').get();
  const plainRefs = [];
  const nestedRefs = [];
  for (const d of badgeSnap.docs) {
    const subs = await d.ref.listCollections();
    (subs.length > 0 ? nestedRefs : plainRefs).push(d.ref);
  }
  log(`\n[badges 컬렉션] 문서 ${badgeSnap.size}개 · 하위 컬렉션 있는 문서 ${nestedRefs.length}개`);

  let badgeDocsDeleted = 0;
  if (execute) {
    for (const part of chunk(plainRefs)) {
      const batch = db.batch();
      part.forEach((ref) => batch.delete(ref));
      await batch.commit();
      badgeDocsDeleted += part.length;
    }
    for (const ref of nestedRefs) {
      await db.recursiveDelete(ref);
      badgeDocsDeleted += 1;
    }
  }

  // 2) users.badges 필드
  let scanned = 0;
  const withField = [];
  let last = null;
  for (;;) {
    let q = db.collection('users')
        .orderBy(admin.firestore.FieldPath.documentId())
        .select('badges')
        .limit(USERS_PAGE);
    if (last) q = q.startAfter(last);
    const page = await q.get();
    if (page.empty) break;
    scanned += page.size;
    for (const d of page.docs) if (hasBadgesField(d.data())) withField.push(d.ref);
    if (page.size < USERS_PAGE) break;
    last = page.docs[page.docs.length - 1];
  }
  log(`[users] 훑은 문서 ${scanned}개 · badges 필드 있는 문서 ${withField.length}개`);

  let fieldsDeleted = 0;
  if (execute) {
    for (const part of chunk(withField)) {
      const batch = db.batch();
      part.forEach((ref) => batch.update(ref, {badges: admin.firestore.FieldValue.delete()}));
      await batch.commit();
      fieldsDeleted += part.length;
    }
  }

  log(`\n삭제: badges 문서 ${badgeDocsDeleted}개 · users.badges 필드 ${fieldsDeleted}개`);
  if (!execute) log('dry-run 이었다 — 아무것도 쓰지 않았다.');
}

if (require.main === module) {
  const args = parseArgs(process.argv.slice(2));
  if (!isAllowedProject(args.projectId)) {
    console.error(`이 스크립트는 DEV 전용입니다. --project ${EXPECTED_DEV_PROJECT}`);
    process.exit(2);
  }
  run(args).then(() => process.exit(0)).catch((e) => {
    console.error('\n실패:', e && e.message ? e.message : e);
    process.exit(1);
  });
}

module.exports = {EXPECTED_DEV_PROJECT, BATCH_LIMIT, parseArgs, isAllowedProject, chunk, hasBadgesField};
