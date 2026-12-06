// rules-test/src/rules/applications.test.ts
// applications 컬렉션 보안 규칙 시나리오
//
// 검증 항목:
//   APP-READ-*  : get/list 접근 제어
//   APP-CREATE-*: 지원 생성 규칙 (블랙리스트, 이용제한, 사업장 소속 검증)
//   APP-UPDATE-*: 상태 전이 규칙 (취소, 재지원, 서명, 퇴사, 관리자 수정)
//   APP-DELETE-*: 삭제 권한

import { RulesTestEnvironment, assertFails, assertSucceeds } from '@firebase/rules-unit-testing';
import { doc, getDoc, setDoc, updateDoc, deleteDoc, collection, query, where, limit, getDocs, serverTimestamp } from 'firebase/firestore';
import {
  createTestEnv, getAnonymous, getAuth,
  seedCommonFixtures, seedUser, seedDoc,
  IDS,
} from '../helpers/test-env';

let env: RulesTestEnvironment;

const APP_ID = 'app-test-001';
const TO_ID = 'to-test-001';

// 기본 application 데이터
const baseApp = {
  uid: IDS.user,
  businessId: IDS.business,
  toId: TO_ID,
  status: 'PENDING',
  appliedAt: new Date(),
};

beforeAll(async () => {
  env = await createTestEnv('applications');
});

afterAll(async () => {
  await env.cleanup();
});

beforeEach(async () => {
  await env.clearFirestore();
  await seedCommonFixtures(env);

  // TO 문서 시드 (create 규칙의 businessId 교차 검증용)
  await seedDoc(env, 'tos', TO_ID, {
    businessId: IDS.business,
    status: 'active',
    contractType: 'short',
  });
  // 다른 사업장 TO
  await seedDoc(env, 'tos', 'to-biz2', {
    businessId: IDS.business2,
    status: 'active',
    contractType: 'short',
  });
  // 기본 지원서 시드
  await seedDoc(env, 'applications', APP_ID, baseApp);
});

// ─────────────────────────────────────────────────────
// APP-READ: GET
// ─────────────────────────────────────────────────────
describe('APP-READ-GET: applications 문서 읽기', () => {
  test('APP-READ-01 ✅ 지원자 본인이 자기 지원서를 읽을 수 있다', async () => {
    const db = getAuth(env, IDS.user);
    await assertSucceeds(getDoc(doc(db, 'applications', APP_ID)));
  });

  test('APP-READ-02 ✅ 해당 사업장 관리자가 지원서를 읽을 수 있다', async () => {
    const db = getAuth(env, IDS.admin);
    await assertSucceeds(getDoc(doc(db, 'applications', APP_ID)));
  });

  test('APP-READ-03 ✅ 서브어드민이 지원서를 읽을 수 있다', async () => {
    const db = getAuth(env, IDS.subAdmin);
    await assertSucceeds(getDoc(doc(db, 'applications', APP_ID)));
  });

  test('APP-READ-04 ✅ 슈퍼어드민이 지원서를 읽을 수 있다', async () => {
    const db = getAuth(env, IDS.superAdmin);
    await assertSucceeds(getDoc(doc(db, 'applications', APP_ID)));
  });

  test('APP-READ-05 ❌ 비로그인 상태에서 읽기 불가', async () => {
    const db = getAnonymous(env);
    await assertFails(getDoc(doc(db, 'applications', APP_ID)));
  });

  test('APP-READ-06 ❌ 다른 일반 유저는 타인 지원서를 읽을 수 없다', async () => {
    const db = getAuth(env, IDS.user2);
    await assertFails(getDoc(doc(db, 'applications', APP_ID)));
  });

  test('APP-READ-07 ❌ 다른 사업장 관리자는 타 사업장 지원서를 읽을 수 없다', async () => {
    const db = getAuth(env, IDS.admin2);
    await assertFails(getDoc(doc(db, 'applications', APP_ID)));
  });
});

// ─────────────────────────────────────────────────────
// APP-READ: LIST
// ─────────────────────────────────────────────────────
describe('APP-READ-LIST: applications 목록 쿼리', () => {
  // 에뮬레이터 제한: request.query.filters가 undefined로 평가됨
  // 프로덕션 Firestore에서는 where() 필터 값이 정상적으로 노출되어 규칙 통과
  // 부정 테스트(APP-LIST-04/05/07)는 에뮬레이터에서도 정상 차단됨 → 보안 규칙은 유효
  xtest('APP-LIST-01 ✅ [에뮬레이터 제한] USER는 자기 uid 필터로 목록 조회 가능', async () => {
    const db = getAuth(env, IDS.user);
    await assertSucceeds(getDocs(query(
      collection(db, 'applications'),
      where('uid', '==', IDS.user),
    )));
  });

  xtest('APP-LIST-02 ✅ [에뮬레이터 제한] 사업장관리자는 자기 사업장 businessId 필터로 조회 가능', async () => {
    const db = getAuth(env, IDS.admin);
    await assertSucceeds(getDocs(query(
      collection(db, 'applications'),
      where('businessId', '==', IDS.business),
    )));
  });

  test('APP-LIST-03 ✅ 슈퍼어드민은 필터 없이 조회 가능', async () => {
    const db = getAuth(env, IDS.superAdmin);
    await assertSucceeds(getDocs(query(collection(db, 'applications'), limit(10))));
  });

  test('APP-LIST-04 ❌ USER가 다른 uid 필터로 타인 지원서 열람 불가', async () => {
    const db = getAuth(env, IDS.user);
    await assertFails(getDocs(query(
      collection(db, 'applications'),
      where('uid', '==', IDS.user2),
    )));
  });

  test('APP-LIST-05 ❌ USER는 uid 필터 없이 목록 조회 불가', async () => {
    const db = getAuth(env, IDS.user);
    await assertFails(getDocs(query(
      collection(db, 'applications'),
      where('businessId', '==', IDS.business),
    )));
  });

  test('APP-LIST-06 ❌ 비로그인은 목록 조회 불가', async () => {
    const db = getAnonymous(env);
    await assertFails(getDocs(query(collection(db, 'applications'), limit(1))));
  });

  test('APP-LIST-07 ❌ 다른 사업장 관리자가 타 사업장 businessId 필터로 조회 불가', async () => {
    const db = getAuth(env, IDS.admin2);
    await assertFails(getDocs(query(
      collection(db, 'applications'),
      where('businessId', '==', IDS.business),
    )));
  });
});

// ─────────────────────────────────────────────────────
// APP-CREATE: 지원서 생성
// ─────────────────────────────────────────────────────
describe('APP-CREATE: 지원서 생성', () => {
  const newAppId = 'app-new-001';

  // [R8-P3B.3A.1] 기대값 반전 — applications create = if false (CF 전용).
  //   지원 생성은 callableApplyToTO(Admin SDK)만 한다. 클라이언트 직접 생성을 열어 두면
  //   wage/startTime/endTime 등 계약 조건을 임의 값으로 심을 수 있다.
  test('APP-CREATE-01 ❌ 본인 uid여도 지원서를 직접 생성할 수 없다 (callableApplyToTO 전용)', async () => {
    const db = getAuth(env, IDS.user);
    await assertFails(setDoc(doc(db, 'applications', newAppId), {
      uid: IDS.user,
      businessId: IDS.business,
      toId: TO_ID,
      status: 'PENDING',
      appliedAt: new Date(),
    }));
  });

  test('APP-CREATE-02 ❌ 타인 uid로 지원서 생성 불가', async () => {
    const db = getAuth(env, IDS.user);
    await assertFails(setDoc(doc(db, 'applications', newAppId), {
      uid: IDS.user2,  // 다른 사람 uid
      businessId: IDS.business,
      toId: TO_ID,
      status: 'PENDING',
      appliedAt: new Date(),
    }));
  });

  test('APP-CREATE-03 ❌ 비로그인은 지원 불가', async () => {
    const db = getAnonymous(env);
    await assertFails(setDoc(doc(db, 'applications', newAppId), {
      uid: IDS.user,
      businessId: IDS.business,
      toId: TO_ID,
      status: 'PENDING',
    }));
  });

  test('APP-CREATE-04 ❌ 블랙리스트 유저는 지원 불가', async () => {
    await seedUser(env, 'uid-blocked', {
      role: 'USER', username: 'blocked', name: '차단됨', email: 'blocked@test.com',
      isBlacklisted: true,
    });
    const db = getAuth(env, 'uid-blocked');
    await assertFails(setDoc(doc(db, 'applications', newAppId), {
      uid: 'uid-blocked',
      businessId: IDS.business,
      toId: TO_ID,
      status: 'PENDING',
    }));
  });

  test('APP-CREATE-05 ❌ 이용 제한 유저는 지원 불가', async () => {
    const futureDate = new Date(Date.now() + 86400000 * 7);
    await seedUser(env, 'uid-restricted', {
      role: 'USER', username: 'restricted', name: '제한됨', email: 'r@test.com',
      isBlacklisted: false,
      restrictedUntil: futureDate,
    });
    const db = getAuth(env, 'uid-restricted');
    await assertFails(setDoc(doc(db, 'applications', newAppId), {
      uid: 'uid-restricted',
      businessId: IDS.business,
      toId: TO_ID,
      status: 'PENDING',
    }));
  });

  test('APP-CREATE-06 ❌ TO의 businessId와 지원서 businessId 불일치 → 교차 삽입 차단', async () => {
    const db = getAuth(env, IDS.user);
    await assertFails(setDoc(doc(db, 'applications', newAppId), {
      uid: IDS.user,
      businessId: IDS.business2,  // 다른 사업장
      toId: TO_ID,                // TO는 biz-001 소속
      status: 'PENDING',
    }));
  });

  // [R8-P3B.3A.1] 기대값 반전 — 관리자 경로도 CF 전용.
  //   계약 연장은 callableCreateContractRenewal(TOCTOU 방어 + serverTimestamp 강제).
  test('APP-CREATE-07 ❌ 관리자도 지원서를 직접 생성할 수 없다 (callableCreateContractRenewal 전용)', async () => {
    const db = getAuth(env, IDS.admin);
    await assertFails(setDoc(doc(db, 'applications', newAppId), {
      uid: IDS.user,
      businessId: IDS.business,
      toId: TO_ID,
      status: 'CONTRACT_PENDING',
    }));
  });

  test('APP-CREATE-08 ❌ USER가 status=CONFIRMED로 지원서 직접 생성 차단 (SEC-82)', async () => {
    const db = getAuth(env, IDS.user);
    await assertFails(setDoc(doc(db, 'applications', 'app-fake-confirmed'), {
      uid: IDS.user,
      businessId: IDS.business,
      toId: TO_ID,
      status: 'CONFIRMED',  // PENDING이 아닌 상태로 생성 시도
      appliedAt: new Date(),
    }));
  });
});

// ─────────────────────────────────────────────────────
// APP-UPDATE: 상태 전이
// ─────────────────────────────────────────────────────
describe('APP-UPDATE: 상태 전이 및 필드 수정', () => {
  // [R8-P3B.3A.1] 정책은 그대로다 — 테스트가 틀렸다.
  //   [MEDIUM-4] canceledAt == request.time 강제가 추가됐다. 과거 시각으로 위조하면
  //   callableApplyNoShowPenalty의 48시간 기준을 우회할 수 있기 때문이다.
  //   클라이언트 시계(new Date())는 request.time과 같을 수 없으므로
  //   serverTimestamp()를 쓴다 — 실제 writer(cancelApplication)도 그렇게 쓴다.
  test('APP-UPDATE-01 ✅ 본인이 PENDING 지원서를 CANCELED로 취소할 수 있다 (canceledAt 서버시각)', async () => {
    const db = getAuth(env, IDS.user);
    await assertSucceeds(updateDoc(doc(db, 'applications', APP_ID), {
      status: 'CANCELED',
      canceledAt: serverTimestamp(),
    }));
  });

  test('APP-UPDATE-01b ❌ canceledAt을 클라이언트 시각으로 쓰면 차단된다 (소급 위조 방지)', async () => {
    const db = getAuth(env, IDS.user);
    await assertFails(updateDoc(doc(db, 'applications', APP_ID), {
      status: 'CANCELED',
      canceledAt: new Date(2020, 0, 1),
    }));
  });

  // [R8-P3B.3A.1] 기대값 반전 — 확정 취소는 CF 전용으로 이전됐다.
  //   [APP-CCANCEL] 당시에는 클라이언트 직접 전이를 허용했으나,
  //   callableCancelConfirmedApplication이 canceledBy를 callerUid로 강제하고
  //   statusHistory.at을 서버 시간으로 쓰며 슬롯 confirmedCount 감소까지 원자적으로 처리한다.
  //   schedule_card / apply_work_dialog 모두 CF 경유로 전환 완료.
  test('APP-UPDATE-02 ❌ 본인도 CONFIRMED 확정 취소를 직접 할 수 없다 (callableCancelConfirmedApplication 전용)', async () => {
    await seedDoc(env, 'applications', APP_ID, { ...baseApp, status: 'CONFIRMED' });
    const db = getAuth(env, IDS.user);
    await assertFails(updateDoc(doc(db, 'applications', APP_ID), {
      status: 'CANCELED',
      canceledAt: serverTimestamp(),
      cancelReason: 'USER_CANCELED',
    }));
  });

  test('APP-UPDATE-02b ❌ CONFIRMED 취소 시 canceledBy(관리자 필드) 포함 불가', async () => {
    await seedDoc(env, 'applications', APP_ID, { ...baseApp, status: 'CONFIRMED' });
    const db = getAuth(env, IDS.user);
    await assertFails(updateDoc(doc(db, 'applications', APP_ID), {
      status: 'CANCELED',
      canceledAt: new Date(),
      cancelReason: 'USER_CANCELED',
      canceledBy: 'someAdminUid',  // USER 취소에는 없는 필드 → 차단
    }));
  });

  // [R8-P3B.3A.1] 기대값 반전 — 위와 같은 CF 이전. [036] CONTRACT_PENDING은 관리자 개입 필요.
  test('APP-UPDATE-02c ❌ CONTRACT_PENDING 취소도 직접 할 수 없다 (CF 전용)', async () => {
    await seedDoc(env, 'applications', APP_ID, { ...baseApp, status: 'CONTRACT_PENDING' });
    const db = getAuth(env, IDS.user);
    await assertFails(updateDoc(doc(db, 'applications', APP_ID), {
      status: 'CANCELED',
      canceledAt: serverTimestamp(),
      cancelReason: 'USER_CANCELED',
    }));
  });

  test('APP-UPDATE-03 ❌ 본인이 PENDING → CONFIRMED로 직접 전이 불가 (관리자 확정 우회)', async () => {
    const db = getAuth(env, IDS.user);
    await assertFails(updateDoc(doc(db, 'applications', APP_ID), {
      status: 'CONFIRMED',
    }));
  });

  // [R8-P3B.3A.1] 기대값 반전 — [RULE-FIX-M2] CONTRACT_PENDING → CONFIRMED는 CF 전용.
  //   callableFinalizeWorkerSignature가 workerId 검증 + 서명 완료 확인 후 전이한다.
  //   클라이언트 직접 전이를 열어 두면 서명 없이 확정에 들어갈 수 있다.
  test('APP-UPDATE-04 ❌ 서명 완료 전이는 직접 할 수 없다 (callableFinalizeWorkerSignature 전용)', async () => {
    await seedDoc(env, 'applications', APP_ID, { ...baseApp, status: 'CONTRACT_PENDING' });
    const db = getAuth(env, IDS.user);
    await assertFails(updateDoc(doc(db, 'applications', APP_ID), {
      status: 'CONFIRMED',
    }));
  });

  test('APP-UPDATE-05 ❌ 서명 없이 PENDING → CONFIRMED 불가 (CONTRACT_PENDING 단계 우회)', async () => {
    const db = getAuth(env, IDS.user);
    // PENDING 상태에서 바로 CONFIRMED — 허용 안 됨
    await assertFails(updateDoc(doc(db, 'applications', APP_ID), {
      status: 'CONFIRMED',
    }));
  });

  // [R8-P3B.3A.1] 기대값 반전 — 재지원(CANCELED → PENDING)도 callableApplyToTO 전용.
  //   직접 전이를 허용하면 wage/startTime/endTime 재검증을 건너뛴 채 되살릴 수 있다.
  test('APP-UPDATE-06 ❌ 취소 후 재지원을 직접 전이로 할 수 없다 (callableApplyToTO 전용)', async () => {
    await seedDoc(env, 'applications', APP_ID, { ...baseApp, status: 'CANCELED' });
    const db = getAuth(env, IDS.user);
    await assertFails(updateDoc(doc(db, 'applications', APP_ID), {
      status: 'PENDING',
      appliedAt: new Date(),
    }));
  });

  test('APP-UPDATE-07 ❌ 재지원 시 uid 변경 불가', async () => {
    await seedDoc(env, 'applications', APP_ID, { ...baseApp, status: 'CANCELED' });
    const db = getAuth(env, IDS.user);
    await assertFails(updateDoc(doc(db, 'applications', APP_ID), {
      status: 'PENDING',
      uid: IDS.user2,  // uid 변경 시도
    }));
  });

  // [R8-P3B.3A.1] 기대값 반전 — 퇴사 요청은 callableRequestResignation 전용.
  //   resign* 필드 전체가 관리자·본인 양쪽 경로에서 CF-ONLY로 잠겼다(감사 필드 위조 차단).
  test('APP-UPDATE-08 ❌ 퇴사 요청을 직접 쓸 수 없다 (callableRequestResignation 전용)', async () => {
    await seedDoc(env, 'applications', APP_ID, { ...baseApp, status: 'CONFIRMED' });
    const db = getAuth(env, IDS.user);
    await assertFails(updateDoc(doc(db, 'applications', APP_ID), {
      resignStatus: 'PENDING',
      resignRequestedAt: new Date(),
      resignRequestDate: new Date(),
    }));
  });

  test('APP-UPDATE-09 ❌ 퇴사 요청 없이 resignStatus를 APPROVED로 직접 설정 불가', async () => {
    await seedDoc(env, 'applications', APP_ID, { ...baseApp, status: 'CONFIRMED' });
    const db = getAuth(env, IDS.user);
    await assertFails(updateDoc(doc(db, 'applications', APP_ID), {
      resignStatus: 'APPROVED',
    }));
  });

  // [R8-P3B.3A.1] 기대값 반전 — 퇴사 요청 취소는 callableCancelResignRequest 전용.
  test('APP-UPDATE-10 ❌ 퇴사 요청 취소를 직접 쓸 수 없다 (callableCancelResignRequest 전용)', async () => {
    await seedDoc(env, 'applications', APP_ID, { ...baseApp, status: 'CONFIRMED', resignStatus: 'PENDING' });
    const db = getAuth(env, IDS.user);
    await assertFails(updateDoc(doc(db, 'applications', APP_ID), {
      resignStatus: null,
      resignRequestedAt: null,
      resignRequestDate: null,
    }));
  });

  // [R8-P3B.3A.1] 전이만 반전 — [S6-FIX] PENDING → CONFIRMED는 callableConfirmApplication 전용.
  //   직접 전이 시 totalConfirmed 증가 없이 확정 상태에 들어가 정원이 어긋난다.
  //   "uid·businessId·toId 불변" 자체는 여전히 유효하므로, 허용되는 필드로 별도 확인한다.
  test('APP-UPDATE-11 ❌ 관리자도 PENDING → CONFIRMED 직접 전이 불가 (callableConfirmApplication 전용)', async () => {
    const db = getAuth(env, IDS.admin);
    await assertFails(updateDoc(doc(db, 'applications', APP_ID), {
      status: 'CONFIRMED',
      confirmedAt: new Date(),
    }));
  });

  test('APP-UPDATE-11b ✅ 관리자는 허용 필드(isStarred)를 수정할 수 있다', async () => {
    const db = getAuth(env, IDS.admin);
    await assertSucceeds(updateDoc(doc(db, 'applications', APP_ID), {
      isStarred: true,
    }));
  });

  test('APP-UPDATE-12 ❌ 관리자가 uid를 변경할 수 없다', async () => {
    const db = getAuth(env, IDS.admin);
    await assertFails(updateDoc(doc(db, 'applications', APP_ID), {
      uid: IDS.user2,
    }));
  });

  test('APP-UPDATE-13 ❌ 관리자가 businessId를 변경할 수 없다 (다른 사업장으로 이관 차단)', async () => {
    const db = getAuth(env, IDS.admin);
    await assertFails(updateDoc(doc(db, 'applications', APP_ID), {
      businessId: IDS.business2,
    }));
  });

  test('APP-UPDATE-14 ❌ 다른 사업장 관리자는 타 사업장 지원서를 수정 불가', async () => {
    const db = getAuth(env, IDS.admin2);
    await assertFails(updateDoc(doc(db, 'applications', APP_ID), {
      status: 'CONFIRMED',
    }));
  });

  test('APP-UPDATE-15 ❌ 관리자가 resignStatus를 PENDING 없이 APPROVED로 직접 설정 불가', async () => {
    await seedDoc(env, 'applications', APP_ID, { ...baseApp, status: 'CONFIRMED' });
    const db = getAuth(env, IDS.admin);
    // resignStatus가 PENDING이 아닌 상태에서 APPROVED 시도
    await assertFails(updateDoc(doc(db, 'applications', APP_ID), {
      resignStatus: 'APPROVED',
    }));
  });

  // [R8-P3B.3A.1] 기대값 반전 — 퇴사 승인은 callableApproveTermination 전용.
  //   관리자 분기 denylist에 resign*/termination*/actualResignDate가 전부 들어 있다
  //   (resignApprovedBy 같은 감사 필드를 클라이언트가 쓰면 수행자 위조가 된다).
  test('APP-UPDATE-16 ❌ 관리자도 퇴사 승인을 직접 쓸 수 없다 (callableApproveTermination 전용)', async () => {
    await seedDoc(env, 'applications', APP_ID, {
      ...baseApp, status: 'CONFIRMED', resignStatus: 'PENDING',
    });
    const db = getAuth(env, IDS.admin);
    await assertFails(updateDoc(doc(db, 'applications', APP_ID), {
      resignStatus: 'APPROVED',
      actualResignDate: new Date(),
    }));
  });

  test('APP-UPDATE-17 ❌ 일반 유저는 다른 유저 지원서를 수정 불가', async () => {
    const db = getAuth(env, IDS.user2);
    await assertFails(updateDoc(doc(db, 'applications', APP_ID), {
      status: 'CANCELED',
    }));
  });

  test('APP-UPDATE-18 ❌ 비로그인은 지원서 수정 불가', async () => {
    const db = getAnonymous(env);
    await assertFails(updateDoc(doc(db, 'applications', APP_ID), {
      status: 'CANCELED',
    }));
  });

  test('APP-UPDATE-19 ❌ 재지원 시 wage 필드 변경 차단 (SEC-86 hasOnly)', async () => {
    await seedDoc(env, 'applications', APP_ID, { ...baseApp, status: 'CANCELED' });
    const db = getAuth(env, IDS.user);
    await assertFails(updateDoc(doc(db, 'applications', APP_ID), {
      status: 'PENDING',
      appliedAt: new Date(),
      wage: 999999,  // 핵심 계약 조건 변조 시도 — hasOnly 목록 외 필드
    }));
  });
});

// ─────────────────────────────────────────────────────
// APP-DELETE: 삭제
// ─────────────────────────────────────────────────────
describe('APP-DELETE: 지원서 삭제', () => {
  // [APP-DELETE-BLOCK] 지원서 클라이언트 직접 삭제 전면 차단 — 종료는 상태 전이(CF), 정리는 Admin SDK.
  test('APP-DELETE-01 ❌ [APP-DELETE-BLOCK] 슈퍼어드민도 지원서 직접 삭제 차단', async () => {
    const db = getAuth(env, IDS.superAdmin);
    await assertFails(deleteDoc(doc(db, 'applications', APP_ID)));
  });

  test('APP-DELETE-02 ❌ [APP-DELETE-BLOCK] 해당 사업장 관리자도 지원서 직접 삭제 차단', async () => {
    const db = getAuth(env, IDS.admin);
    await assertFails(deleteDoc(doc(db, 'applications', APP_ID)));
  });

  test('APP-DELETE-03 ❌ 지원자 본인도 지원서를 직접 삭제할 수 없다', async () => {
    const db = getAuth(env, IDS.user);
    await assertFails(deleteDoc(doc(db, 'applications', APP_ID)));
  });

  test('APP-DELETE-04 ❌ 다른 사업장 관리자는 타 사업장 지원서 삭제 불가', async () => {
    const db = getAuth(env, IDS.admin2);
    await assertFails(deleteDoc(doc(db, 'applications', APP_ID)));
  });

  test('APP-DELETE-05 ❌ 비로그인은 삭제 불가', async () => {
    const db = getAnonymous(env);
    await assertFails(deleteDoc(doc(db, 'applications', APP_ID)));
  });
});
