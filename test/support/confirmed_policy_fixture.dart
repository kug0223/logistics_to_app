// [Q26 · 12-05] 시험 사업장 문서에 넣는 '근태·급여 기준 확인됨' 필드 한 벌.
//   공고 등록 준비(Home '사업장' 칸 · 공고 등록 폼 열림)가 서버 gate(srvAttendancePolicyBlock)처럼
//   기준 확인을 요구하게 됐다. 운영 흐름에서 공고를 내는 사업장은 언제나 확인돼 있으므로
//   그 상태를 그리는 시험 fixture 도 같은 사실을 갖는다. 값 = 앱 기본 기준 7 숫자 · 확인 증거(시각·주체·역할).
import 'package:ALfit/models/core/business_model.dart';
import 'package:cloud_firestore/cloud_firestore.dart';

Map<String, dynamic> confirmedPolicyFields({String confirmedBy = 'owner'}) {
  final rules = AttendanceRules.defaults().toMap();
  return {
    'attendanceRules': rules,
    'attendancePolicyConfirmation': {
      for (final k in const ['earlyWindow', 'earlyArrivalUnit', 'lateGrace', 'lateUnit', 'lateWindow', 'overtimeUnit', 'earlyLeaveUnit'])
        k: rules[k],
      'confirmedAt': Timestamp.fromDate(DateTime(2026, 10, 1)),
      'confirmedBy': confirmedBy,
      'actorRole': AttendancePolicyConfirmation.actorBusinessAdmin,
    },
  };
}
