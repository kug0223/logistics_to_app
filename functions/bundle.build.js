/* eslint-disable */
// [A3a 2026-12-03] 배포용 번들 빌드 — tsc 산출(lib/index.js)을 진입점으로 esbuild 로 한 파일(dist/index.js)을 만든다.
//
//   왜: index.ts 를 도메인 파일 97 개로 나눈 뒤 콜드 적재가 파일 수만큼 느려졌다(모듈 해석·읽기).
//       번들은 우리 코드(+의존성)를 한 파일로 묶어 해석·읽기 횟수를 줄인다. 소스·tsc 산출은 그대로(시험용).
//   진입점 = tsc 결과 lib/index.js → 시험이 검증한 JS 와 같은 코드를 묶는다(esbuild 의 TS 변환 차이 0).
//
//   사용:  node bundle.build.js [--mode=b1|b2] [--out=dist] [--meta=<파일>] [--prefer-rest] [--sourcemap]
//     b1 = 우리 코드만 한 파일(의존성 external) · b2 = 의존성까지 포함(EXTERNAL_B2 만 external) · 기본 b2
//     --prefer-rest = 측정 전용 변형(Firestore REST 전송) · 배포 빌드에서 쓰지 않는다.
//     --preserve-symlinks = 도구 시험용(접합점 node_modules 사본)
'use strict';
const path = require('path');
const fs = require('fs');
const esbuild = require('esbuild');

const args = Object.fromEntries(process.argv.slice(2).map((a) => {
  const m = /^--([^=]+)(?:=(.*))?$/.exec(a);
  return m ? [m[1], m[2] === undefined ? true : m[2]] : [a, true];
}));
const MODE = args.mode || 'b2';
const OUT_DIR = path.resolve(__dirname, args.out || 'dist');
const ENTRY = path.join(__dirname, 'lib', 'index.js');

// b2 에서도 묶지 않는 의존성 — 이유는 A3a_report.md §2.
const EXTERNAL_B2 = [
  // remote-config 조건 평가용 WASM 을 __dirname 기준으로 읽는다(묶으면 경로가 깨진다). 우리 코드는 remoteConfig 미사용 —
  // 쓰게 되더라도 external 이면 배포 node_modules 에서 그대로 읽힌다.
  'farmhash-modern',
];

if (!fs.existsSync(ENTRY)) {
  console.error('lib/index.js 가 없다 — 먼저 tsc 빌드');
  process.exit(1);
}

const plugins = [];
if (args['prefer-rest']) {
  // 측정 전용: common/firebase.js 의 getFirestore() 를 preferRest 설정으로 바꾼다.
  plugins.push({
    name: 'prefer-rest',
    setup(b) {
      b.onLoad({filter: /[\\/]lib[\\/]common[\\/]firebase\.js$/}, async (a) => {
        let s = await fs.promises.readFile(a.path, 'utf8');
        const before = s;
        s = s.replace(/\(0, firestore_1\.getFirestore\)\(\)/, '(0, firestore_1.initializeFirestore)((0, app_1.getApp)(), {preferRest: true})');
        if (s === before) throw new Error('prefer-rest 치환 실패');
        if (!/app_1\.getApp|const app_1/.test(s)) throw new Error('app_1 없음');
        return {contents: s, loader: 'js'};
      });
    },
  });
}

(async () => {
  const t0 = Date.now();
  const res = await esbuild.build({
    absWorkingDir: __dirname, // 모듈 표식(// lib/x.js) 경로를 functions 기준으로 고정 — check_deploy_parity 가 모듈 단위로 비교
    entryPoints: [ENTRY],
    outfile: path.join(OUT_DIR, 'index.js'),
    bundle: true,
    platform: 'node',
    target: 'node22',
    format: 'cjs',
    packages: MODE === 'b1' ? 'external' : undefined,
    external: MODE === 'b1' ? [] : EXTERNAL_B2,
    keepNames: true,
    legalComments: 'none',
    sourcemap: args.sourcemap ? 'external' : false,
    metafile: true,
    logLevel: 'warning',
    plugins,
    // 시험용: node_modules 가 접합점인 사본에서 빌드할 때 모듈 표식 경로를 원본과 같게(배포 빌드에서는 쓰지 않음)
    preserveSymlinks: !!args['preserve-symlinks'],
  });
  if (args.meta) fs.writeFileSync(path.resolve(args.meta), JSON.stringify(res.metafile));
  const out = res.metafile.outputs[Object.keys(res.metafile.outputs).find((k) => k.endsWith('index.js'))];
  console.log(`[bundle] mode=${MODE}${args['prefer-rest'] ? '+preferRest' : ''} → ${path.relative(__dirname, OUT_DIR)}/index.js · ` +
    `${out.bytes} B · 입력 ${Object.keys(res.metafile.inputs).length} 파일 · ${Date.now() - t0} ms`);
})().catch((e) => {
  console.error(e);
  process.exit(1);
});
