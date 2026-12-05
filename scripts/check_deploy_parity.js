#!/usr/bin/env node
/**
 * [R8-P5.2 → A3a 2026-12-03 분리·번들 구조로 갱신] 배포 drift 검사 — "고쳤다"와 "배포됐다"는 다르다.
 *
 * 2026-09-21 감사에서, repo 에 있는 보안 수정이 DEV 에 없는 채로 몇 주가 지난 것이
 * 여러 건 확인됐다. 배포 시각만 보면 최신이라 아무 문제 없어 보였기 때문에 오래 드러나지 않았다.
 * 이 스크립트는 시각이 아니라 내용을 본다.
 *
 * A3a 전(옛 방식): 배포 zip 의 src/index.ts 를 export 블록 단위로 비교했다. index.ts 가 도메인 파일 83 개로
 * 나뉘고(A3-분리) 배포 산출이 번들 한 파일(functions/dist/index.js · bundle.build.js)이 되면서 그 전제가 깨졌다
 * (게다가 firebase.json ignore 에 src 가 들어간 뒤로 zip 에는 src 가 없다).
 *
 * 지금 방식:
 *   1. 배포된 각 함수의 source zip 을 내려받아 **실행 코드**를 읽는다.
 *        - dist/index.js(번들): esbuild 모듈 표식(`// lib/x.js` · `// node_modules/...`)으로 모듈 조각을 나눈다.
 *        - lib/**.js(분리 tsc 산출 · 번들 이전): 파일 = 모듈.
 *        - 그 밖(분리 전 단일 lib/index.js · src/index.ts 만 있음): 모듈 단위 비교 불가 → LEGACY LAYOUT 로 표시(재배포 권장).
 *   2. 로컬 HEAD 빌드(functions/dist/index.js — 먼저 `npm --prefix functions run build`)를 같은 방식으로 나눠
 *      모듈마다 주석·공백·번들 내부 이름(require_x 등)을 지운 코드로 비교한다.
 *   3. 다른 우리 모듈(lib/x.js → src/x.ts) → fn_deploy_impact 의 import 폐포 → 영향 받는 export 만 CODE DRIFT.
 *      의존성 모듈(node_modules)이 다르면 그 zip 으로 배포된 함수 전부 DEPS DRIFT.
 *   4. HEAD 에 있는데 배포되지 않은 함수(DEPLOY MISSING) · 배포에만 있는 함수(DEPLOYED ONLY).
 *   5. firestore.rules / storage.rules 배포본과 로컬 파일 바이트 비교 · Cloud Run 옛 revision 서빙.
 *
 * 사용:  node scripts/check_deploy_parity.js
 *        node scripts/check_deploy_parity.js --offline-dir <풀어 둔 배포 소스 디렉터리>   (네트워크 0 · 모든 HEAD 함수가
 *            그 소스로 배포됐다고 가정하고 코드 비교만 — 도구 자체 시험용)
 * 종료코드: drift 가 하나라도 있으면 1, 없으면 0, 입력 오류 2.
 *
 * 인증: functions/ 아래의 admin SDK 키(gitignore 대상)를 쓴다. 키가 없으면 무엇이 필요한지 알려주고 종료한다.
 */
const fs = require('fs');
const os = require('os');
const path = require('path');
const https = require('https');
const cp = require('child_process');
const impact = require('./fn_deploy_impact');

const ROOT = path.resolve(__dirname, '..');
const FN = path.join(ROOT, 'functions');
const PROJECT = 'alfit-89567';

function loadAdmin() {
  const keyFile = fs.readdirSync(FN).find((f) => /-adminsdk-.*\.json$/.test(f));
  if (!keyFile) {
    console.error('admin SDK 키를 functions/ 에서 찾지 못했습니다 (functions/*-adminsdk-*.json).');
    process.exit(2);
  }
  const key = require(path.join(FN, keyFile));
  if (key.project_id !== PROJECT) {
    console.error(`키의 project_id 가 ${PROJECT} 가 아닙니다: ${key.project_id}`);
    process.exit(2);
  }
  const admin = require(path.join(FN, 'node_modules', 'firebase-admin'));
  if (!admin.apps.length) admin.initializeApp({credential: admin.credential.cert(key)});
  return {admin, key};
}

const download = (url, tok, file) => new Promise((res, rej) => {
  https.get(url, {headers: {Authorization: 'Bearer ' + tok}}, (s) => {
    if (s.statusCode === 301 || s.statusCode === 302) {
      s.resume(); return download(s.headers.location, tok, file).then(res, rej);
    }
    if (s.statusCode !== 200) { s.resume(); return rej(new Error('HTTP ' + s.statusCode)); }
    const w = fs.createWriteStream(file);
    s.pipe(w); w.on('finish', () => res(file)); w.on('error', rej);
  }).on('error', rej);
});

const getJson = (host, p, tok) => new Promise((res, rej) => {
  https.get({host, path: p, headers: {Authorization: 'Bearer ' + tok}}, (s) => {
    s.setEncoding('utf8'); // 멀티바이트가 청크 경계에서 깨지면 없는 drift 가 보인다
    let b = ''; s.on('data', (c) => b += c);
    s.on('end', () => { try { res(JSON.parse(b)); } catch (e) { rej(new Error('HTTP ' + s.statusCode)); } });
  }).on('error', rej);
});

/** 주석과 공백을 지운다 — 문자열 리터럴은 남긴다. */
function codeOnly(src) {
  let out = ''; let i = 0; const n = src.length; let inS = null;
  while (i < n) {
    const c = src[i]; const c2 = src[i + 1];
    if (inS) {
      out += c;
      if (c === '\\') { out += (c2 === undefined ? '' : c2); i += 2; continue; }
      if (c === inS) inS = null;
      i++; continue;
    }
    if (c === '"' || c === "'" || c === '`') { inS = c; out += c; i++; continue; }
    if (c === '/' && c2 === '/') { while (i < n && src[i] !== '\n') i++; continue; }
    if (c === '/' && c2 === '*') { i += 2; while (i < n && !(src[i] === '*' && src[i + 1] === '/')) i++; i += 2; out += ' '; continue; }
    out += c; i++;
  }
  return out.replace(/\s+/g, ' ').trim();
}

/** 번들 내부 이름(모듈 추가·삭제로 번호가 밀리는 것)을 지운다. */
const normBundle = (s) => codeOnly(s).replace(/\b(require|init|import)_[A-Za-z0-9_$]+\b/g, '$1_X')
    .replace(/\b(exports|module)\d+\b/g, '$1');

const MARK = /^[ \t]*\/\/ ((?:lib\/\S+\.js)|(?:node_modules\/\S+))[ \t]*$/gm;
/**
 * 번들 원문 → {모듈 경로: 정규화 코드}
 * @param {string} text dist/index.js 원문
 * @return {Object<string, string>} 모듈별 코드
 */
function splitBundle(text) {
  const marks = []; MARK.lastIndex = 0; let m;
  while ((m = MARK.exec(text))) marks.push({i: m.index, p: m[1]});
  const out = {};
  for (let k = 0; k < marks.length; k++) {
    const body = text.slice(marks[k].i, k + 1 < marks.length ? marks[k + 1].i : text.length);
    out[marks[k].p] = (out[marks[k].p] || '') + normBundle(body.replace(/^.*\n/, ''));
  }
  return out;
}

/**
 * 배포 소스(파일 목록 + 읽기 함수) → {layout, modules}
 * @param {string[]} list zip 안 파일 목록
 * @param {Function} read 경로 → 원문
 * @return {{layout: string, modules: Object<string, string>}} 배치와 모듈
 */
function modulesOf(list, read) {
  if (list.includes('dist/index.js')) return {layout: 'bundle', modules: splitBundle(read('dist/index.js'))};
  const libs = list.filter((f) => /^lib\/.+\.js$/.test(f));
  if (libs.some((f) => f.split('/').length > 2)) {
    const modules = {};
    for (const f of libs) modules[f] = codeOnly(read(f));
    return {layout: 'tsc-split', modules};
  }
  return {layout: 'legacy', modules: {}};
}

/**
 * 로컬 HEAD: dist 번들(배포 대상) 또는 tsc 산출
 * @param {string} layout 비교할 배치
 * @return {Object<string, string>} 모듈별 코드
 */
function localModules(layout) {
  if (layout === 'tsc-split') {
    const modules = {};
    const walk = (d, rel) => {
      for (const e of fs.readdirSync(d, {withFileTypes: true})) {
        const r = rel + '/' + e.name;
        if (e.isDirectory()) walk(path.join(d, e.name), r);
        else if (e.name.endsWith('.js')) modules['lib' + r] = codeOnly(fs.readFileSync(path.join(d, e.name), 'utf8'));
      }
    };
    walk(path.join(FN, 'lib'), '');
    return modules;
  }
  return splitBundle(fs.readFileSync(path.join(FN, 'dist', 'index.js'), 'utf8'));
}

/**
 * 두 모듈 표 비교
 * @param {Object<string, string>} dep 배포본
 * @param {Object<string, string>} loc 로컬
 * @return {{ours: string[], deps: string[]}} 다른 우리 src 경로 · 다른 의존성 패키지
 */
function diffModules(dep, loc) {
  const ours = new Set(); const deps = new Set();
  for (const k of new Set([...Object.keys(dep), ...Object.keys(loc)])) {
    if (dep[k] === loc[k]) continue;
    if (k.startsWith('lib/')) ours.add('src/' + k.slice(4).replace(/\.js$/, '.ts'));
    else deps.add(k.replace(/^node_modules\/((?:@[^/]+\/)?[^/]+).*$/, '$1'));
  }
  return {ours: [...ours].sort(), deps: [...deps].sort()};
}

/** @return {string[]} HEAD 의 배포 대상 이름(트리거가 붙은 export) */
function headTargets() {
  process.env.GCLOUD_PROJECT = process.env.GCLOUD_PROJECT || 'demo-parity';
  process.env.FIREBASE_CONFIG = process.env.FIREBASE_CONFIG || JSON.stringify({projectId: 'demo-parity'});
  const m = require(path.join(FN, 'dist', 'index.js'));
  return Object.keys(m).filter((n) => typeof m[n] === 'function' && m[n].__endpoint).sort();
}

function checkLocalBuildFresh() {
  const dist = path.join(FN, 'dist', 'index.js');
  if (!fs.existsSync(dist)) { console.error('functions/dist/index.js 가 없다 — 먼저 npm --prefix functions run build'); process.exit(2); }
  const t = fs.statSync(dist).mtimeMs;
  const stale = Object.keys(impact.snapshot(FN)).filter((f) => fs.statSync(path.join(FN, f)).mtimeMs > t);
  if (stale.length) {
    console.error(`dist/index.js 가 소스보다 오래됐다(${stale.slice(0, 3).join(', ')} …) — 먼저 npm --prefix functions run build`);
    process.exit(2);
  }
}

/**
 * @param {Array<{id:string, entryPoint:string, hash:string}>} ours 배포된 함수
 * @param {Object<string, {list:string[], read:Function}>} srcByHash zip 내용
 * @return {object[]} drift
 */
function compareFunctions(ours, srcByHash) {
  const drift = [];
  const head = headTargets();
  const headSet = new Set(head);
  const graph = impact.buildGraph(FN);
  const locCache = {};
  const perHash = {};
  for (const [h, z] of Object.entries(srcByHash)) {
    const dep = modulesOf(z.list, z.read);
    if (dep.layout === 'legacy') { perHash[h] = {layout: 'legacy'}; console.log(`   소스 ${h.slice(0, 10)} · legacy`); continue; }
    const loc = locCache[dep.layout] || (locCache[dep.layout] = localModules(dep.layout));
    const d = diffModules(dep.modules, loc);
    const aff = impact.closure(graph, d.ours);
    perHash[h] = {layout: dep.layout, d, aff};
    console.log(`   소스 ${h.slice(0, 10)} · ${dep.layout} · 모듈 ${Object.keys(dep.modules).length} · 다른 우리 모듈 ${d.ours.length}` +
      `${d.ours.length ? ' (' + d.ours.slice(0, 5).join(',') + ')' : ''} · 다른 의존성 ${d.deps.length}`);
  }
  for (const f of ours) {
    const P = perHash[f.hash];
    if (!headSet.has(f.entryPoint)) { drift.push({what: f.id, kind: 'DEPLOYED ONLY'}); continue; }
    if (P.layout === 'legacy') { drift.push({what: f.id, kind: 'LEGACY LAYOUT', detail: '분리·번들 이전 배포본 — 모듈 비교 불가 · 재배포 권장'}); continue; }
    if (P.d.deps.length) { drift.push({what: f.id, kind: 'DEPS DRIFT', detail: P.d.deps.slice(0, 5).join(',')}); continue; }
    const file = graph.exportsOf.get(f.entryPoint);
    if (file && P.aff.has(file)) {
      drift.push({what: f.id, kind: 'CODE DRIFT', detail: P.d.ours.slice(0, 5).join(',')});
    }
  }
  const deployed = new Set(ours.map((f) => f.entryPoint));
  for (const n of head) if (!deployed.has(n)) drift.push({what: n, kind: 'DEPLOY MISSING'});
  return drift;
}

function report(drift) {
  if (drift.length) {
    const kinds = {};
    drift.forEach((d) => kinds[d.kind] = (kinds[d.kind] || 0) + 1);
    console.log('\n배포본이 HEAD 와 다릅니다: ' + Object.entries(kinds).map(([k, v]) => `${k} ${v}`).join(' · '));
    drift.forEach((d) => console.log(`   ${d.kind.padEnd(15)} ${d.what}${d.since ? '  (배포 ' + d.since + ')' : ''}${d.detail ? '  ← ' + d.detail : ''}`));
    const fns = drift.filter((d) => d.kind !== 'rules' && d.kind !== 'DEPLOYED ONLY').map((d) => 'functions:' + d.what);
    if (fns.length) {
      console.log(`\n다시 배포할 함수 ${fns.length}개 (첫 10개 명령 · 전체는 drift 목록):`);
      console.log(`   FUNCTIONS_DISCOVERY_TIMEOUT=180 firebase deploy --only ${fns.slice(0, 10).join(',')} --project ${PROJECT}`);
    }
    drift.filter((d) => d.kind === 'rules').forEach((d) => console.log(
        `   firebase deploy --only ${d.what === 'storage.rules' ? 'storage' : 'firestore:rules'} --project ${PROJECT}`));
  } else {
    console.log('\n배포본이 HEAD 와 일치합니다.');
  }
}

module.exports = {codeOnly, splitBundle, modulesOf, diffModules, compareFunctions};

if (require.main === module) {
  const argv = process.argv.slice(2);
  const off = argv.indexOf('--offline-dir');
  if (off >= 0) {
    // 도구 시험: 풀어 둔 배포 소스 하나를 HEAD 의 모든 함수가 쓰는 것으로 보고 코드만 비교한다.
    checkLocalBuildFresh();
    const dir = path.resolve(argv[off + 1]);
    const list = [];
    const walk = (d, rel) => {
      for (const e of fs.readdirSync(d, {withFileTypes: true})) {
        const r = rel ? rel + '/' + e.name : e.name;
        if (e.isDirectory()) walk(path.join(d, e.name), r); else list.push(r);
      }
    };
    walk(dir, '');
    const read = (f) => fs.readFileSync(path.join(dir, f), 'utf8');
    const ours = headTargets().map((n) => ({id: n, entryPoint: n, hash: 'offline'}));
    console.log('── Functions (offline)');
    const drift = compareFunctions(ours, {offline: {list, read}});
    console.log(`   검사 ${ours.length}개 / drift ${drift.length}개`);
    report(drift);
    process.exit(drift.length ? 1 : 0);
  }

  (async () => {
    checkLocalBuildFresh();
    const WORK = fs.mkdtempSync(path.join(os.tmpdir(), 'parity-'));
    const {admin, key} = loadAdmin();
    const tok = (await admin.credential.cert(key).getAccessToken()).access_token;
    const drift = [];

    // ── 1. Rules ───────────────────────────────────────────────
    console.log('── Rules');
    const rel = await getJson('firebaserules.googleapis.com', `/v1/projects/${PROJECT}/releases`, tok);
    for (const r of rel.releases || []) {
      const short = r.name.split('/').pop();
      const local = short.includes('firestore') ? 'firestore.rules' : short.includes('storage') ? 'storage.rules' : null;
      if (!local) continue;
      const rs = await getJson('firebaserules.googleapis.com', '/v1/' + r.rulesetName, tok);
      const remote = ((rs.source || {}).files || [])[0];
      if (!remote) continue;
      const norm = (s) => s.replace(/^﻿/, '').replace(/\r\n/g, '\n').replace(/[ \t]+$/gm, '').trim();
      const same = norm(fs.readFileSync(path.join(ROOT, local), 'utf8')) === norm(remote.content);
      console.log(`   ${same ? 'OK  ' : 'DRIFT'} ${local}  (배포 ${String(r.updateTime).slice(0, 10)})`);
      if (!same) drift.push({what: local, kind: 'rules'});
    }

    // ── 2. Functions ───────────────────────────────────────────
    console.log('── Functions');
    const listed = JSON.parse(cp.execSync(
        `firebase functions:list --project ${PROJECT} --json`,
        {cwd: ROOT, maxBuffer: 1 << 28, encoding: 'utf8'})).result || [];
    const ours = listed.filter((f) => f.source && f.source.storageSource && f.codebase === 'default');
    const byHash = {};
    ours.forEach((f) => { if (!byHash[f.hash]) byHash[f.hash] = f; });
    const srcByHash = {};
    for (const [h, f] of Object.entries(byHash)) {
      const ss = f.source.storageSource;
      const zip = path.join(WORK, h + '.zip');
      await download(`https://storage.googleapis.com/storage/v1/b/${ss.bucket}/o/` +
        `${encodeURIComponent(ss.object)}?alt=media&generation=${ss.generation}`, tok, zip);
      const list = cp.execSync(`unzip -Z1 "${zip}"`, {maxBuffer: 1 << 28, encoding: 'utf8'}).split(/\r?\n/).filter(Boolean);
      srcByHash[h] = {list, read: (p) => cp.execSync(`unzip -p "${zip}" "${p}"`, {maxBuffer: 1 << 28, encoding: 'utf8'})};
    }
    drift.push(...compareFunctions(ours, srcByHash));

    // ── 3. 실제로 트래픽을 받는 revision ────────────────────────
    //   [R8-P5.3] 함수 메타데이터가 새 artifact 를 가리켜도 새 revision 이 기동에 실패하면 Cloud Run 은 옛 revision 을
    //   계속 서빙한다. 2026-09-21 전체 배포에서 리전 CPU 쿼터로 21개가 그 상태가 됐다.
    console.log('── Cloud Run revision');
    let rpage = ''; const services = [];
    do {
      const r = await getJson('run.googleapis.com',
          `/v2/projects/${PROJECT}/locations/asia-northeast3/services?pageSize=100${rpage}`, tok);
      (r.services || []).forEach((s) => services.push(s));
      rpage = r.nextPageToken ? '&pageToken=' + r.nextPageToken : '';
    } while (rpage);
    let stale = 0;
    for (const s of services) {
      const svc = s.name.split('/').pop();
      const created = (s.latestCreatedRevision || '').split('/').pop();
      const ready = (s.latestReadyRevision || '').split('/').pop();
      if (!created || !ready || created === ready) continue;
      const fn = (ours.find((f) => f.runServiceId === svc) || {}).id || svc;
      drift.push({what: fn, kind: 'STALE REVISION', detail: `서빙중 ${ready} / 최신 ${created}`});
      stale++;
    }
    console.log(`   서비스 ${services.length}개 / 옛 revision 서빙 ${stale}개`);
    console.log(`   검사 ${ours.length}개 / drift ${drift.length}개`);
    report(drift);
    fs.rmSync(WORK, {recursive: true, force: true});
    process.exit(drift.length ? 1 : 0);
  })().catch((e) => { console.error(e.message); process.exit(2); });
}
