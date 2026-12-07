// [B9 · 개념 지도 판정 · 2026-12-07] 사람 이름 대체 표기 — 한 곳.
//   이름이 없을 때 화면마다 '근무자'·'해당 근무자'·'이름 없음'·'알 수 없음'·'지원자'로 갈라 쓰던 사본을 모은다.
//   어떤 이름을 넘길지(name · displayName · officialName · nameWithPersonNo)는 호출부의 용도 그대로 두고,
//   비었을 때의 말만 역할별로 정한다 — 근무자 '근무자' · 지원자 '지원자' · 그 밖의 사람 '이름 없음'.

/// 이름이 없을 때 대신 부를 역할.
enum PersonRole { worker, applicant, other }

abstract final class PersonName {
  static const workerFallback = '근무자';
  static const applicantFallback = '지원자';
  static const otherFallback = '이름 없음';

  /// [name] 이 null 이거나 공백뿐이면 [role] 의 대체어.
  static String of(String? name, {PersonRole role = PersonRole.worker}) {
    if (name != null && name.trim().isNotEmpty) return name;
    return switch (role) {
      PersonRole.worker => workerFallback,
      PersonRole.applicant => applicantFallback,
      PersonRole.other => otherFallback,
    };
  }

  static String worker(String? name) => of(name);
  static String applicant(String? name) => of(name, role: PersonRole.applicant);
}
