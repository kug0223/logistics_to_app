'use strict';
// [12-06 Codex 최종 감사 F1] 확정 batch2 미완료 표지(confirmFinalizePending)의 생명주기.
//   예전: 확정 batch2 실패 → 되돌림이 표지를 남김 → 관리자 승인이 그 표지를 이어받음 → 확정 재호출이
//         '내 batch2 재시도'로 오인 → 또 실패하면 정상 승인과 카운터를 PENDING 으로 되돌림.
//   CML-1 되돌림 두 곳이 표지를 지운다 · CML-2 승인 writer 가 지난 표지를 지운다(옛 데이터에 남은 표지 포함)
//   CML-3 같은 순서(확정 실패→승인→확정 재호출) = 멱등 성공 · 계약 대기·카운터 그대로
//   원본 재현: records/work/core-final-confirm-invite-repro.cjs(Codex) — 실제 원문을 메모리에서 변환 · 외부 의존만 대역.
const {test} = require('node:test');
const fs = require('fs');
const vm = require('vm');
const path = require('path');
const assert = require('assert/strict');
const repo = path.join(__dirname, '..', '..');
const ts = require(path.join(repo, 'functions/node_modules/typescript'));
const source = fs.readFileSync(path.join(repo, 'functions/src/application/confirm_application.ts'), 'utf8');
class Timestamp {
  constructor(ms) { this.ms = ms; }
  toMillis() { return this.ms; }
  toDate() { return new Date(this.ms); }
  static now() { return new Timestamp(1900000000000); }
  static fromMillis(ms) { return new Timestamp(ms); }
}
class HttpsError extends Error { constructor(code, message, details) { super(message); this.code = code; this.details = details; } }
const fv = {
  delete: () => ({op:'delete'}), increment: n => ({op:'increment',n}),
  serverTimestamp: () => Timestamp.now(), arrayUnion: (...values) => ({op:'arrayUnion',values}),
};
let docs = {};
let generatedId = 0;
const clone = x => x instanceof Timestamp ? new Timestamp(x.ms) : Array.isArray(x) ? x.map(clone) : x && typeof x === 'object' ? Object.fromEntries(Object.entries(x).map(([k,v])=>[k,clone(v)])) : x;
function ref(p) { return {path:p, id:p.split('/').pop(), collection:k=>collection(p+'/'+k), get:async()=>snapshot(p)}; }
function collection(p) { return {doc:k=>ref(p+'/'+(k || 'fakejob'+(++generatedId)))}; }
function snapshot(p) { const data=clone(docs[p]); return {exists:data!==undefined, ref:ref(p), data:()=>data}; }
function apply(p, patch, replace=false) {
  if(replace) docs[p]={};
  const target=docs[p] ||= {};
  for(const [key,v] of Object.entries(patch)) {
    const parts=key.split('.'); let obj=target;
    for(const part of parts.slice(0,-1)) obj=obj[part] ||= {};
    const k=parts.at(-1);
    if(v?.op==='delete') delete obj[k];
    else if(v?.op==='increment') obj[k]=(obj[k] || 0)+v.n;
    else if(v?.op==='arrayUnion') obj[k]=[...(obj[k]||[]),...v.values];
    else obj[k]=clone(v);
  }
}
function writer() {
  const ops=[];
  return {get:async r=>snapshot(r.path),update:(r,p)=>ops.push(()=>apply(r.path,p)),
    set:(r,p)=>ops.push(()=>apply(r.path,p,true)), create:(r,p)=>ops.push(()=>apply(r.path,p,true)),
    commit:async()=>{for(const op of ops)op();}};
}
const db = {collection, runTransaction:async cb=>{const tx=writer();const answer=await cb(tx);await tx.commit();return answer;},
  batch:()=>({...writer(), commit:async()=>{throw new Error('INJECTED_BATCH2_FAILURE');}})};
const no=()=>{};
const stubs = {
 'firebase-functions/v2/https':{HttpsError}, 'firebase-admin/firestore':{Timestamp},
 'firebase-admin':{firestore:{Timestamp,FieldValue:fv}},
 '../contract_period':{contractPeriodEndMs:()=>null,CONTRACT_PERIOD_RULE_VERSION:'stub'},
 './shared':{srvAssertAppPromiseMinWageInTx52:no,srvBuildMatchingProvenance:()=>({}),srvProbeLegacyIdCardObject:no,
   srvResolveMatchingReadiness:()=>({ready:true}),srvWithLegacyIdCardObject:x=>x},
 '../common/application':{srvApplySeatCommitOverlap:no,srvCollectSeatCommitOverlap:async()=>({toCancel:[]})},
 './commitment_gates':{srvAssertCommitmentContractReadyInTx:no,srvAssertCommitmentSeatOpen:no,srvCommitmentPolicySnapshotFields:()=>({})},
 '../common/callable':{onCall:(_,cb)=>cb,srvAssertAccountNotFrozenInTx:no,srvAssertNoRestrictionForNewCommitment:no},
 '../common/documents':{BIZ_DOC_REVIEW_COL:'reviews',srvBizReviewId:(b,u)=>b+'_'+u},
 '../common/firebase':{db}, '../common/statuses':require(path.join(repo,'functions/lib/common/statuses')),
 '../common/notify':{NOTIF_JOB_COL:'jobs',srvNotificationJobDoc:(_,v)=>v}, '../common/kst':{srvKstDayStartMs:x=>x},
 '../common/to_counters':{getWorkDetailCount:()=>({confirmedCount:0})},
 '../common/guard':{authorizeBusiness:no,requireAuth:()=> 'admin'},
 './confirm':{srvReassertMatchingReadinessInTx:()=>({}),srvCapacityTargetWds:(_,wds)=>wds},
};
const compiled=ts.transpileModule(source,{compilerOptions:{module:ts.ModuleKind.CommonJS,target:ts.ScriptTarget.ES2022}}).outputText;
const exportsObj={};
vm.runInNewContext(compiled,{exports:exportsObj,require:k=>{if(!(k in stubs))throw Error('Unexpected import '+k);return stubs[k];}, console:{warn:no,error:no}});
const call=()=>exportsObj.callableConfirmApplication({data:{applicationId:'A',businessId:'biz'}});
const digest=()=>({status:docs['applications/A'].status,marker:docs['applications/A'].confirmFinalizePending,
  totalPending:docs['tos/to'].totalPending,totalConfirmed:docs['tos/to'].totalConfirmed});
const failBatch2=async()=>{await assert.rejects(call(),/INJECTED_BATCH2_FAILURE/);};
function seed(marker) {
  docs={
    'applications/A':Object.assign({status:'PENDING',businessId:'biz',uid:'worker',toId:'to',selectedWorkType:'work',
      workDate:Timestamp.fromMillis(1900000000000),startTime:'09:00',endTime:'18:00'}, marker ? {confirmFinalizePending:true} : {}),
    'tos/to':{workDetails:[],totalPending:1,totalConfirmed:0,workTypeConfirmedCounts:{work:0}},
    'businesses/biz':{},'users/worker':{},
  };
}
async function approve() {
  const approval=fs.readFileSync(path.join(repo,'functions/src/application/confirm.ts'),'utf8');
  const from=approval.indexOf('      tx.update(appRef, {',approval.indexOf('// W1: Application → CONTRACT_PENDING'));
  const to=approval.indexOf('      queueApproveNotice(tx);',from);
  assert.ok(from>0 && to>from, '승인 W1/W2 원문 위치');
  const approvalWrites=ts.transpileModule(approval.slice(from,to),{compilerOptions:{target:ts.ScriptTarget.ES2022}}).outputText;
  await db.runTransaction(async tx=>vm.runInNewContext(approvalWrites,{tx,appRef:ref('applications/A'),freshData:clone(docs['applications/A']),
    approveBizFresh:snapshot('businesses/biz'),srvCommitmentPolicySnapshotFields:()=>({}),approveReviewProvenance:{},
    approveToId:'to',approveWorkType:'work',approveSlotId:null,approveSlotRef:null,approveSlotFresh:null,
    approveToRef:ref('tos/to'),approveToFresh:snapshot('tos/to'),db,admin:{firestore:{FieldValue:fv}},
    CONFIRM_FINALIZE_PENDING_FIELD:require(path.join(repo,'functions/lib/common/statuses')).CONFIRM_FINALIZE_PENDING_FIELD}));
}

test('CML-1 확정 batch2 실패 뒤 되돌림은 표지를 남기지 않는다', async () => {
  seed(false);
  await failBatch2();
  assert.deepStrictEqual(digest(), {status:'PENDING',marker:undefined,totalPending:1,totalConfirmed:0});
});

test('CML-2 승인은 지난 표지를 이어받지 않는다(옛 데이터 잔여 포함)', async () => {
  seed(true);
  await approve();
  assert.deepStrictEqual(digest(), {status:'CONTRACT_PENDING',marker:undefined,totalPending:0,totalConfirmed:1});
});

test('CML-3 확정 실패 → 승인 → 확정 재호출 = 멱등 · 승인 보존', async () => {
  seed(false);
  await failBatch2();
  await approve();
  await call();
  assert.deepStrictEqual(digest(), {status:'CONTRACT_PENDING',marker:undefined,totalPending:0,totalConfirmed:1});
});
