// [N5 reader · 판정303r D] 근로자 일정 상세 — 공고를 못 읽어도 본인 약속은 지원서 · 정확히 연결된 본인 계약 스냅샷으로.
//
//   303r n5_review §3: 일정 상세는 공고 단건을 읽고, 비공개 공고(근로자 rules 거절)·없음·네트워크 실패를 모두 null 로 접어
//   정산·입금 예정·공제 행이 말없이 빠졌다. 휴게를 모르면 0분으로 '예정 시간'을 계산했다. 매칭 실패 땐 기본값 WorkDetailData 를
//   만들어 확정 약속처럼 썼다.
//   고정하는 것
//     · 공고 비공개(denied)·없음(missing)·실패(failed) → 한 줄 안내(실패만 '다시 시도') + 지원서 약속값(시간·급여) 그대로
//     · 정산/입금 예정 = 공고 업무 → 정확히 연결된 본인 계약 스냅샷(값이 저장된 때만) → '정산 정보 확인 필요'
//     · 계약 연결 판정(지원서 id · 근로자 uid) — 다른 지원서·다른 사람 계약은 쓰지 않음 · 계약 스냅샷 기본값을 확정값으로 쓰지 않음
//     · 레거시 누락: 휴게 null → 예정 시간 숨김 · 공제 null → '공제 확인 필요' · 시작/끝 비면 '근무시간 확인 필요' · 임금 0 → 확인 필요
//     · 사업장·업무 안내 읽기 실패가 약속값 표시를 막지 않음 · 추가 조회 0(공고 단건 get 이 유일한 공고 읽기)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'support/visible_text.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'package:ALfit/models/core/application_model.dart';
import 'package:ALfit/models/core/business_model.dart';
import 'package:ALfit/models/core/employment_contract_model.dart';
import 'package:ALfit/models/core/insurance_rate_model.dart';
import 'package:ALfit/models/core/to_model.dart';
import 'package:ALfit/models/core/work_detail_data.dart';
import 'package:ALfit/services/work_type_guide_resolver.dart';
import 'package:ALfit/widgets/dialogs/schedule_detail_dialog.dart';
import 'package:ALfit/widgets/dialogs/schedule_detail_reads.dart';

ApplicationModel _app({int? breakMinutes, String? tax, String start = '09:00', String end = '18:00', int wage = 12000}) =>
    ApplicationModel(
      id: 'app1',
      toId: 'to1',
      businessId: 'biz1',
      businessName: '평택 물류센터',
      toTitle: '단기 모집',
      workDate: DateTime(2026, 11, 3),
      startTime: start,
      endTime: end,
      uid: 'u1',
      selectedWorkType: '상하차',
      wage: wage,
      wageType: 'hourly',
      status: AppStatus.confirmed,
      appliedAt: DateTime(2026, 10, 1),
      breakMinutes: breakMinutes,
      taxDeductionType: tax,
    );

BusinessModel _business() => BusinessModel(
      id: 'biz1',
      name: '평택 물류센터',
      ownerId: 'admin1',
      businessNumber: '000-00-00000',
      address: '경기도 평택시 진위면 마산8로 10',
      category: '물류',
      subCategory: '창고',
      isApproved: true,
      createdAt: DateTime(2025),
    );

TOModel _to({String workType = '상하차'}) => TOModel(
      id: 'to1',
      businessId: 'biz1',
      businessName: '평택 물류센터',
      type: 'flex',
      title: '단기 모집',
      creatorUID: 'admin1',
      status: TOStatus.active,
      deadlineType: 'NONE',
      hoursBeforeStart: 0,
      workDetails: [
        WorkDetailData(
          wdId: 'wd1',
          workType: workType,
          wage: 12000,
          requiredCount: 2,
          startTime: '09:00',
          endTime: '18:00',
          breakMinutes: 60,
          payScheduleType: 'next_day',
          payScheduleTime: '17:30',
          taxDeductionType: InsuranceRateModel.typeFreelancer33,
        ),
      ],
      totalRequired: 2,
      totalConfirmed: 1,
      totalPending: 0,
      isPublished: true,
      publishMode: 'immediate',
      createdAt: DateTime(2026, 9, 1),
      statusUpdatedAt: DateTime(2026, 9, 1),
    );

EmploymentContractModel _contract({String appId = 'app1', String workerId = 'u1', String? payType = 'monthly'}) =>
    EmploymentContractModel(
      id: 'c_$appId',
      applicationId: appId,
      applicationIds: [appId],
      businessId: 'biz1',
      workerId: workerId,
      isLongTerm: false,
      toId: 'to1',
      workDetailId: '',
      status: ContractStatus.completed,
      snapshot: ContractSnapshot(
        businessName: '평택 물류센터',
        businessNumber: '000-00-00000',
        businessAddress: '주소',
        ownerName: '대표',
        workerName: '근로자',
        workType: '상하차',
        workPlace: '주소',
        isLongTerm: false,
        startTime: '09:00',
        endTime: '18:00',
        breakMinutes: 0,
        wage: 12000,
        wageType: 'hourly',
        payScheduleType: payType,
        payScheduleDay: payType == null ? null : 25,
        payScheduleTime: payType == null ? null : '17:00',
      ),
      createdAt: DateTime(2026, 10, 2),
    );

class _Reads {
  int toReads = 0;
  final List<ScheduleToRead> script;
  bool bizThrows = false;
  bool catalogThrows = false;
  _Reads(this.script);
  ScheduleDetailReads get reads => ScheduleDetailReads(
        businessById: (_) async {
          if (bizThrows) throw StateError('biz');
          return _business();
        },
        toByApplication: (_) async => throw StateError('예전 경로를 쓰면 안 된다'),
        workTypeCatalog: (_) async {
          if (catalogThrows) throw StateError('catalog');
          return WorkTypeCatalog.empty;
        },
        toReadByApplication: (_) async {
          final r = script[toReads < script.length ? toReads : script.length - 1];
          toReads++;
          return r;
        },
      );
}

Future<void> _pump(WidgetTester t, ApplicationModel app, _Reads r, {EmploymentContractModel? contract}) async {
  t.view.physicalSize = const Size(390, 2600);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
  await t.pumpWidget(MaterialApp(
    home: Scaffold(body: ScheduleDetailDialog(key: UniqueKey(), application: app, reads: r.reads, contract: contract)),
  ));
  for (var i = 0; i < 10; i++) {
    await t.pump(const Duration(milliseconds: 50));
  }
}

bool _has(String part) => findVisibleTextContaining(part).evaluate().isNotEmpty;

const ScheduleToRead _denied = (to: null, access: ScheduleToAccess.denied);
const ScheduleToRead _failed = (to: null, access: ScheduleToAccess.failed);
const ScheduleToRead _missing = (to: null, access: ScheduleToAccess.missing);

void main() {
  setUpAll(() async => initializeDateFormatting('ko_KR'));

  testWidgets('SD-1 비공개(권한 거절) — 안내 1줄 · 시간·급여는 지원서 · 정산/공제는 확인 필요 · 다시 시도 없음', (t) async {
    final r = _Reads([_denied]);
    await _pump(t, _app(breakMinutes: 60), r);
    expect(_has('공고 정보를 볼 수 없어요(비공개 등)'), isTrue);
    expect(_has('09:00 ~ 18:00'), isTrue);
    expect(_has('12,000원'), isTrue);
    expect(_has('정산 정보 확인 필요'), isTrue);
    expect(_has('공제 확인 필요'), isTrue, reason: '지원서 공제 null 을 공제 없음으로 바꾸지 않는다');
    expect(find.text('다시 시도'), findsNothing);
    expect(r.toReads, 1, reason: '공고 읽기 1회 — 추가 조회 0');
  });

  testWidgets('SD-2 실패 — 실패라고 말하고 다시 시도 · 다시 읽어 성공하면 공고 업무 값으로', (t) async {
    final r = _Reads([_failed, (to: _to(), access: ScheduleToAccess.ok)]);
    await _pump(t, _app(), r);
    expect(_has('공고 정보를 불러오지 못했어요'), isTrue);
    await t.tap(find.text('다시 시도'));
    for (var i = 0; i < 10; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
    expect(r.toReads, 2);
    expect(_has('공고 정보를 불러오지 못했어요'), isFalse);
    expect(_has('익일'), isTrue, reason: '공고 업무의 정산');
    expect(_has('정산 정보 확인 필요'), isFalse);
  });

  testWidgets('SD-3 삭제(없음) — 삭제 안내 · 약속값 그대로', (t) async {
    await _pump(t, _app(), _Reads([_missing]));
    expect(_has('삭제된 공고예요'), isTrue);
    expect(_has('09:00 ~ 18:00'), isTrue);
  });

  testWidgets('SD-4 연결된 본인 계약 스냅샷의 정산 주기를 쓴다 · 다른 지원서/다른 사람/값 없는 계약은 쓰지 않는다', (t) async {
    await _pump(t, _app(), _Reads([_denied]), contract: _contract());
    expect(_has('월급 정산'), isTrue);
    expect(_has('매월 25일'), isTrue);
    expect(_has('정산 정보 확인 필요'), isFalse);
    for (final c in [_contract(appId: 'other'), _contract(workerId: 'u2'), _contract(payType: null)]) {
      await _pump(t, _app(), _Reads([_denied]), contract: c);
      expect(_has('월급 정산'), isFalse);
      expect(_has('정산 정보 확인 필요'), isTrue);
    }
  });

  testWidgets('SD-5 휴게 — 지원서 약속 휴게로 예정 시간 · 모르면(null) 0분으로 계산하지 않고 숨김', (t) async {
    await _pump(t, _app(breakMinutes: 60), _Reads([_denied]));
    expect(_has('· 예정 8h'), isTrue);
    await _pump(t, _app(), _Reads([_denied]));
    expect(_has('· 예정'), isFalse);
  });

  testWidgets('SD-6 레거시 누락 — 시작/끝 없음 · 임금 0 은 지어내지 않는다', (t) async {
    await _pump(t, _app(start: '', end: '', wage: 0), _Reads([_denied]));
    expect(_has('근무시간 확인 필요'), isTrue);
    expect(_has('0원'), isFalse);
    expect(_has('확인 필요'), isTrue);
  });

  testWidgets('SD-7 사업장·업무 안내 읽기 실패가 약속값 표시를 막지 않는다', (t) async {
    final r = _Reads([(to: _to(), access: ScheduleToAccess.ok)])
      ..bizThrows = true
      ..catalogThrows = true;
    await _pump(t, _app(), r);
    expect(_has('09:00 ~ 18:00'), isTrue);
    expect(_has('익일'), isTrue);
    expect(t.takeException(), isNull);
  });

  testWidgets('SD-8 공고는 읽었지만 업무 매칭 실패 — 기본값 업무로 복원하지 않고 확인 필요 · 공제는 지원서 값', (t) async {
    await _pump(t, _app(tax: InsuranceRateModel.typeDailyWorker), _Reads([(to: _to(workType: '피킹'), access: ScheduleToAccess.ok)]));
    expect(_has('정산 정보 확인 필요'), isTrue);
    expect(_has('공제 확인 필요'), isFalse);
    expect(find.text('다시 시도'), findsNothing);
  });

  testWidgets('SD-9 정상 공고 — 예전 행 그대로(공고 업무 정산·공제 · 안내 줄 없음)', (t) async {
    await _pump(t, _app(), _Reads([(to: _to(), access: ScheduleToAccess.ok)]));
    expect(_has('익일'), isTrue);
    expect(_has('공고 정보를'), isFalse);
    expect(_has('삭제된 공고예요'), isFalse);
    expect(_has('정산 정보 확인 필요'), isFalse);
    expect(_has('· 예정 8h'), isTrue, reason: '공고 업무 휴게 60');
  });
}
