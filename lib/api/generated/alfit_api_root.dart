// 생성 파일 — 손으로 고치지 않는다. 정본: tools/api_gen/alfit_api_spec.tsv
// 다시 만들기: dart run tools/api_gen/gen_alfit_api.dart (test/api/api_codegen_drift_test.dart 가 대조)

import '../api_transport.dart';
import '../read_bundle_api.dart';
import 'posting_api.dart';
import 'application_api.dart';
import 'attendance_api.dart';
import 'wage_api.dart';
import 'contract_api.dart';
import 'business_api.dart';
import 'auth_api.dart';
import 'profile_api.dart';
import 'notification_api.dart';
import 'stats_api.dart';
import 'home_api.dart';

/// 서버 호출 창구 — 화면·위젯·컨트롤러는 이것만 쓴다(httpsCallable 직접 0).
class AlfitApi {
  AlfitApi(this.transport)
      : posting = PostingApi(transport),
        application = ApplicationApi(transport),
        attendance = AttendanceApi(transport),
        wage = WageApi(transport),
        contract = ContractApi(transport),
        business = BusinessApi(transport),
        auth = AuthApi(transport),
        profile = ProfileApi(transport),
        notification = NotificationApi(transport),
        stats = StatsApi(transport),
        home = HomeApi(transport),
        readBundle = const ReadBundleApi();

  static final AlfitApi instance = AlfitApi(ApiTransport.instance);

  final ApiTransport transport;
  final PostingApi posting;
  final ApplicationApi application;
  final AttendanceApi attendance;
  final WageApi wage;
  final ContractApi contract;
  final BusinessApi business;
  final AuthApi auth;
  final ProfileApi profile;
  final NotificationApi notification;
  final StatsApi stats;
  final HomeApi home;
  final ReadBundleApi readBundle;
}
