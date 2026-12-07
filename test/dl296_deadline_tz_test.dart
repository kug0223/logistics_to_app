// [D296-DL-01 · 다음 pair 준비] 슬롯 마감·공개 시각의 근무일은 KST 달력일 — 기기 시간대와 무관해야 한다.
//   slot.date 는 KST 자정 instant(예: 2026-11-29 KST = 2026-11-28T15:00Z)를 기기 시간대로 읽은 DateTime 이다(slot_model.dart:134).
//   UTC 기기에서는 그 성분이 11-28 이라, 성분으로 계산하면 마감이 정확히 하루 일찍 저장됐다.
//   이 시험은 'UTC 기기'를 isUtc DateTime 으로, '기기 local' 을 toLocal() 로 흉내 낸다. 시험 PC 가 KST 면 local = KST 기기다.
//   미국 시간대는 Dart 에서 흉내 낼 수 없어 서버 시험(dl296_deadline_tz.test.js)이 맡는다.

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/models/core/slot_model.dart';
import 'package:ALfit/models/core/work_detail_data.dart';
import 'package:ALfit/services/firestore_service.dart';
import 'support/app_source.dart';

WorkDetailData _wd(String type, String start) => WorkDetailData(
      wdId: 'wd_$type',
      workType: type,
      wage: 12000,
      wageType: 'hourly',
      requiredCount: 2,
      startTime: start,
      endTime: '18:00',
    );

String _code(String p) => readAppSource(p)
    .replaceAll('\r\n', '\n')
    .split('\n')
    .where((l) => !l.trimLeft().startsWith('//'))
    .join('\n');

void main() {
  // 2026-11-29 KST 자정
  final instant = DateTime.fromMillisecondsSinceEpoch(DateTime.utc(2026, 11, 28, 15).millisecondsSinceEpoch, isUtc: true);
  final now = DateTime.utc(2026, 11, 27, 21);
  final defs = [_wd('포장', '10:00'), _wd('분류', '13:00')];

  for (final entry in {
    'UTC 기기(isUtc 성분 = 11-28)': instant,
    '기기 local(시험 PC 시간대)': instant.toLocal(),
  }.entries) {
    test('DL-1 slotDeadlineUpdateData — ${entry.key} → 2026-11-28T23:00Z / 2026-11-29T02:00Z', () {
      final slot = SlotModel(id: 'd20261129', toId: 'T1', date: entry.value, workDetails: defs);
      final data = slotDeadlineUpdateData(
          slot: slot, newWorkDetails: defs, deadlineType: 'HOURS_BEFORE', hoursBeforeStart: 2, now: now);
      final wds = (data['workDetails'] as List).cast<Map<String, dynamic>>();
      DateTime dl(Map<String, dynamic> m) => (m['applicationDeadline'] as Timestamp).toDate().toUtc();
      expect(dl(wds[0]), DateTime.utc(2026, 11, 28, 23));
      expect(dl(wds[1]), DateTime.utc(2026, 11, 29, 2));
      expect((data['applicationDeadline'] as Timestamp).toDate().toUtc(), DateTime.utc(2026, 11, 28, 23));
    });
  }

  test('DL-2 기기 시간대 날짜 성분으로 마감·공개 시각을 계산하는 원문 0(edit_to_screen 단건·일괄 · to_firestore 2곳)', () {
    final edit = _code('lib/screens/business_admin/to_management/edit_to_screen.dart');
    final tf = _code('lib/services/firestore/to_firestore.dart');
    for (final src in [edit, tf]) {
      expect(src.contains('slot.date.year, slot.date.month, slot.date.day'), isFalse,
          reason: 'slot.date(기기 시간대) 성분으로 서버 저장값을 계산하면 KST 가 아닌 기기에서 하루가 밀린다');
    }
    // [INV1 G10] 마감은 SlotDeadline.hoursBeforeStart(slot.date, …) — 근무일을 Kst.atMinutes(KST 달력일)로 읽는다.
    final slotDeadline = RegExp(r'SlotDeadline\.hoursBeforeStart\(\s*slot\.date,');
    expect(slotDeadline.allMatches(edit).length, 2, reason: '단건·일괄 두 곳');
    expect(edit.contains('slotDate.year, slotDate.month, slotDate.day'), isFalse, reason: '슬롯 공개 시각(_calcSlotVisibleFrom)도 같은 꼴');
    expect(edit.contains('final kstDay = FormatHelper.toKstDate(slotDate);'), isTrue);
    expect(slotDeadline.allMatches(tf).length, 1, reason: '마감 재계산(INV1 G10)');
    expect('final kstDay = FormatHelper.toKstDate(slot.date);'.allMatches(tf).length, 1, reason: '공개 시각');
  });
}
