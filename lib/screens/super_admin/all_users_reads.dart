/// 전체 사용자 화면이 **목록을 만들 때** 나가는 읽기 경계.
///
/// 외부 호출(`callableGetAllUsers`)만 잘라낸다 — 파싱·필터는 화면에 남긴다.
/// 쓰기(블랙리스트·제재 해제)는 이 경계에 넣지 않는다.
/// 시험은 `reads:` 로 대역을 넣고, 실제 화면은 [AllUsersReads.of] 가 창구를 부른다.
library;

import '../../api/alfit_api.dart';

class AllUsersReads {
  const AllUsersReads({required this.allUsersRaw});

  /// 서버가 돌려준 `users` 원본 리스트. 파싱 전 값이다.
  final Future<List<Object?>> Function() allUsersRaw;

  factory AllUsersReads.of() => AllUsersReads(
        allUsersRaw: () async {
          final data = await AlfitApi.instance.profile.getAllUsers(
              null, const ApiCallOptions(timeout: Duration(seconds: 30)));
          return (data['users'] as List?) ?? const [];
        },
      );
}
