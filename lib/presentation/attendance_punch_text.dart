// [12-07 P2 · 실기기 4차] 출퇴근 시각 표기 — 저장된 최종 시각(checkInAt)은 인정 규칙(PP-ATT-PUNCH · 반올림·관리자 수정)을
//   거친 **인정 시각**이다. 원본(originalCheckInAt · 실제로 찍은 시각)과 다를 때 '실제 출근'이라 부르면 거짓이 된다
//   (예: 01:31 출근 → 화면 '실제 출근 02:00'). 인정 시각 정책은 그대로 두고 이름만 바로 붙인다.
//   같으면 '출근' 하나 · 다르면 '인정 출근' + '(실제 01:31)'.
// [B9 · 12-07 개념 지도 판정] 관리자 보조줄도 같은 비교([differs])와 같은 이름('실제')을 쓴다 — [actualLine].
//   원본이 없으면 실제 시각으로 단정하지 않는다(줄 없음). 계산·저장·인정 정책(PP-ATT-PUNCH)은 그대로.

import '../time/kst.dart';

/// 출근/퇴근 한 칸의 이름과 값.
typedef PunchText = ({String label, String value});

abstract final class AttendancePunchText {
  /// [finalText] = 화면에 이미 쓰던 최종 시각 문자열('02:00' · '12/8 02:00' 등) · [finalHm]/[originalHm] = 비교용 'HH:mm'.
  static PunchText of({
    required bool isCheckIn,
    required String finalText,
    String? finalHm,
    String? originalHm,
  }) {
    final base = isCheckIn ? '출근' : '퇴근';
    if (!differs(finalHm: finalHm, originalHm: originalHm)) return (label: base, value: finalText);
    return (label: '인정 $base', value: '$finalText (실제 ${Kst.trimToHm(originalHm)})');
  }

  /// 인정 시각과 실제로 찍은 시각이 다른가 — 'HH:mm' 까지 비교(초 무시). 한쪽이라도 없으면 false.
  static bool differs({String? finalHm, String? originalHm}) {
    final f = Kst.trimToHm(finalHm);
    final o = Kst.trimToHm(originalHm);
    return f != null && o != null && f != o;
  }

  /// 출근·퇴근 한 쌍을 한 칸에 보일 때의 이름 — 한쪽이라도 인정 시각이 원본과 다르면 '인정 출퇴근', 아니면 '출퇴근'.
  ///   [실기기6 P9] 명세 창이 저장(인정) 시각에 '실제 출퇴근'을 붙여 01:31 출근이 '실제 02:00'으로 보였다.
  ///   원본은 같은 칸 아래 [actualLine] 으로 보인다.
  static String pairLabel({
    String? checkIn,
    String? checkOut,
    String? originalCheckIn,
    String? originalCheckOut,
  }) =>
      differs(finalHm: checkIn, originalHm: originalCheckIn) ||
              differs(finalHm: checkOut, originalHm: originalCheckOut)
          ? '인정 출퇴근'
          : '출퇴근';

  /// 관리자 보조줄 — 출근·퇴근 중 하나라도 다를 때만 '실제 출퇴근 09:06 ~ 18:30' · '실제 출근 09:06' · '실제 퇴근 18:30'.
  ///   같거나 원본이 없으면 null(줄을 그리지 않는다).
  static String? actualLine({
    String? checkIn,
    String? checkOut,
    String? originalCheckIn,
    String? originalCheckOut,
  }) {
    if (!differs(finalHm: checkIn, originalHm: originalCheckIn) &&
        !differs(finalHm: checkOut, originalHm: originalCheckOut)) {
      return null;
    }
    final rawIn = Kst.trimToHm(originalCheckIn);
    final rawOut = Kst.trimToHm(originalCheckOut);
    if (rawIn != null && rawOut != null) return '실제 출퇴근 $rawIn ~ $rawOut';
    return rawIn != null ? '실제 출근 $rawIn' : '실제 퇴근 $rawOut';
  }
}
