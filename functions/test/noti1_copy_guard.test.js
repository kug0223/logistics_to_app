'use strict';
/**
 * [NOTI1 · 2026-12-08] 서버 알림 문구 가드 — 알림 제목·본문 문자열에 이모지 0 · 느낌표 0.
 *
 *   대표 12-08: "알림 멘트와 불필요한 이모지 대신 깔끔하고 세련된 느낌으로" (예: '내일 근무 알림 📅').
 *   기준: records/work/noti1/voice_guide.md (NOTI_VOICE).
 *
 *   대상 식(functions/src/**.ts · 주석 제외):
 *     · 객체 속성 `title:` · `body:` 의 값 식
 *     · 알림 본문·제목 지역 변수 대입 (`const|let body|title|notifBody|notifTitle|fcmBody|taBody|approveBody|rjBody =`,
 *       `notifBody =` · `fcmBody =` · `body =` 재대입)
 *     · 마감 자동 취소 본문 람다 (`srvCancelPendingForExpiredTypes(` · `srvExpiryCancelPending(` 인자의 `=> \`…\``)
 *   값 식 안의 문자열 리터럴(따옴표 · 템플릿의 글자 부분)만 검사한다. `${…}` 안 코드는 보지 않는다(그 안의 리터럴은 따로 센다).
 *
 *   NOTI1-01 이모지 0 · NOTI1-02 '!' 0 · NOTI1-03 검사 범위가 비지 않았다(리터럴 수 하한) · NOTI1-04 스캐너 음성 시험.
 */
const test = require('node:test');
const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');

const SRC = path.join(__dirname, '..', 'src');

const EMOJI = /[⌚⌛⏩-⏳⏸-⏺◽◾☔☕♈-♓♿⚓⚡⚪⚫⚽⚾⛄⛅⛎⛔⛪⛲⛳⛵⛺⛽✅✊✋✨❌❎❓-❕❗➕-➗➰➿⬛⬜⭐⭕️]|[\u{1F000}-\u{1FAFF}]/u;

function walk(dir) {
  const out = [];
  for (const e of fs.readdirSync(dir, {withFileTypes: true})) {
    const p = path.join(dir, e.name);
    if (e.isDirectory()) out.push(...walk(p));
    else if (e.name.endsWith('.ts')) out.push(p);
  }
  return out;
}

/** 주석을 같은 길이의 공백으로 지운다(문자열 안의 // 는 보존). */
function stripComments(src) {
  let out = '';
  let i = 0;
  const n = src.length;
  while (i < n) {
    const c = src[i];
    if (c === '/' && src[i + 1] === '/') {
      while (i < n && src[i] !== '\n') { out += ' '; i++; }
      continue;
    }
    if (c === '/' && src[i + 1] === '*') {
      while (i < n && !(src[i] === '*' && src[i + 1] === '/')) { out += src[i] === '\n' ? '\n' : ' '; i++; }
      out += '  '; i += 2;
      continue;
    }
    if (c === '"' || c === '\'' || c === '`') {
      const end = skipString(src, i);
      out += src.slice(i, end); i = end;
      continue;
    }
    out += c; i++;
  }
  return out;
}

function skipString(src, i) {
  const q = src[i];
  let p = i + 1;
  while (p < src.length) {
    const c = src[p];
    if (c === '\\') { p += 2; continue; }
    if (c === q) return p + 1;
    if (q === '`' && c === '$' && src[p + 1] === '{') { p = skipExpr(src, p + 2, '}'); continue; }
    p++;
  }
  return p;
}

/** 깊이 0 에서 끝 문자(들)가 나올 때까지 식을 건너뛴다. 반환 = 끝 위치(끝 문자 다음이 아니라, '}' 종료는 다음). */
function skipExpr(src, i, closer) {
  let depth = 0;
  let p = i;
  while (p < src.length) {
    const c = src[p];
    if (c === '"' || c === '\'' || c === '`') { p = skipString(src, p); continue; }
    if (c === '(' || c === '[' || c === '{') depth++;
    else if (c === ')' || c === ']' || c === '}') {
      if (depth === 0) return closer === '}' ? p + 1 : p;
      depth--;
    } else if (depth === 0 && closer === null && (c === ',' || c === ';')) return p;
    p++;
  }
  return p;
}

/** 식 안 문자열 리터럴의 글자 부분. */
function literalsIn(expr) {
  const lits = [];
  let i = 0;
  while (i < expr.length) {
    const c = expr[i];
    if (c === '"' || c === '\'') {
      const end = skipString(expr, i);
      lits.push(expr.slice(i + 1, end - 1));
      i = end; continue;
    }
    if (c === '`') {
      let p = i + 1; let buf = '';
      while (p < expr.length && expr[p] !== '`') {
        if (expr[p] === '\\') { buf += expr.slice(p, p + 2); p += 2; continue; }
        if (expr[p] === '$' && expr[p + 1] === '{') {
          const end = skipExpr(expr, p + 2, '}');
          lits.push(...literalsIn(expr.slice(p + 2, end - 1)));
          buf += '${}'; p = end; continue;
        }
        buf += expr[p]; p++;
      }
      lits.push(buf);
      i = p + 1; continue;
    }
    i++;
  }
  return lits;
}

const STARTS = [
  /\b(?:title|body)\s*:\s*/g,
  /\b(?:const|let)\s+(?:title|body|notifBody|notifTitle|fcmBody|taBody|approveBody|rjBody)\s*(?::\s*string\s*)?=\s*/g,
  /(?:^|[\s;{])(?:notifBody|fcmBody|body)\s*=\s*(?!=)/g,
];

/** 한 소스의 알림 문구 리터럴 [{line, text}] */
function notificationLiterals(raw) {
  const src = stripComments(raw);
  const res = [];
  const seen = new Set();
  const lineOf = (pos) => src.slice(0, pos).split('\n').length;
  const take = (pos) => {
    if (seen.has(pos)) return;
    seen.add(pos);
    const end = skipExpr(src, pos, null);
    const expr = src.slice(pos, end);
    if (!/["'`]/.test(expr)) return;
    for (const t of literalsIn(expr)) res.push({line: lineOf(pos), text: t});
  };
  for (const re of STARTS) {
    re.lastIndex = 0;
    let m;
    while ((m = re.exec(src)) !== null) take(m.index + m[0].length);
  }
  const lam = /(?:srvCancelPendingForExpiredTypes|srvExpiryCancelPending)\(/g;
  let m;
  while ((m = lam.exec(src)) !== null) {
    const end = skipExpr(src, m.index + m[0].length, ')');
    const args = src.slice(m.index, end);
    const arrow = /=>\s*/g; let a;
    while ((a = arrow.exec(args)) !== null) take(m.index + a.index + a[0].length);
  }
  return res;
}

function scanAll() {
  const hits = [];
  for (const f of walk(SRC)) {
    const rel = path.relative(path.join(__dirname, '..'), f).split(path.sep).join('/');
    for (const l of notificationLiterals(fs.readFileSync(f, 'utf8'))) hits.push({file: rel, ...l});
  }
  return hits;
}

test('NOTI1-01 서버 알림 제목·본문에 이모지 0', () => {
  const bad = scanAll().filter((h) => EMOJI.test(h.text));
  assert.deepStrictEqual(bad.map((h) => `${h.file}:${h.line} ${h.text}`), []);
});

test('NOTI1-02 서버 알림 제목·본문에 느낌표 0', () => {
  const bad = scanAll().filter((h) => h.text.includes('!'));
  assert.deepStrictEqual(bad.map((h) => `${h.file}:${h.line} ${h.text}`), []);
});

test('NOTI1-03 검사 범위가 비지 않았다 — 알려진 알림 파일과 리터럴 수 하한', () => {
  const hits = scanAll();
  assert.ok(hits.length >= 150, `리터럴 ${hits.length}개 — 스캐너가 알림 문구를 거의 못 읽었다`);
  const files = new Set(hits.map((h) => h.file));
  for (const f of ['src/notification/scheduler_attendance.ts', 'src/application/invitation.ts',
    'src/notification/scheduler_contract.ts', 'src/wage/wage_finalize.ts', 'src/notification/scheduler_posting.ts']) {
    assert.ok(files.has(f), `${f} 가 검사 범위에 없다`);
  }
  const texts = hits.map((h) => h.text);
  assert.ok(texts.some((t) => t.includes('내일 근무')), '내일 근무 안내 문구를 못 읽었다');
  assert.ok(texts.some((t) => t.includes('지원이 자동 취소')), '마감 자동 취소 람다를 못 읽었다');
});

test('NOTI1-04 스캐너 음성 시험 — 알림 문구는 잡고, 로그·주석은 세지 않는다', () => {
  const src = [
    '// title: "주석 📅!"',
    'console.log("로그 ✅!");',
    'const p = {title: "내일 근무 알림 📅", body: `${a ? "도착!" : ""}끝`};',
    'const body = x ? "가" : "나!";',
    'notifBody = `⏰ ${n}건`;',
    'await srvExpiryCancelPending(docs, now, "R", (d) => `${d.b} 취소 🎉`);',
  ].join('\n');
  const lits = notificationLiterals(src).map((l) => l.text);
  assert.ok(lits.includes('내일 근무 알림 📅'));
  assert.ok(lits.includes('도착!'));
  assert.ok(lits.includes('나!'));
  assert.ok(lits.some((t) => t.startsWith('⏰')));
  assert.ok(lits.some((t) => t.includes('취소 🎉')));
  assert.ok(!lits.some((t) => t.includes('주석') || t.includes('로그')));
  assert.ok(EMOJI.test('📅') && EMOJI.test('⚠️') && !EMOJI.test('출근 → 퇴근 · • ★'));
});

module.exports = {notificationLiterals};
