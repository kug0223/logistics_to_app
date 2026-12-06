import 'package:flutter/foundation.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import '../api/alfit_api.dart';
import '../models/core/user_model.dart';
import '../utils/format_helper.dart';
import '../utils/toast_helper.dart';
import 'fcm_service.dart';
import 'firestore_service.dart';
import 'auth/login_gate.dart';
import '../utils/server_reject_codes.dart' show deletionBlockMessageOf, actionErrorMessage;
import 'auth/restriction_policy.dart';

/// [R7-P4.4E.11C.0C §2·§15] 계정 삭제가 마지막 단계에서 멈춘 상태.
///
///   `Auth 존재 + users/{uid} 없음 + tombstone 존재` 에서 조건 없이
///   signOut 하면 로그인 → 로그아웃 루프가 되고 삭제를 끝낼 수 없다.
///   그래서 Auth 세션을 **유지한 채** throw 해서 재개 화면으로 보낸다.
class DeletionRecoveryRequiredException implements Exception {
  final String message;
  const DeletionRecoveryRequiredException({
    this.message = '이전 탈퇴 처리가 완료되지 않았습니다.',
  });
  @override
  String toString() => 'DeletionRecoveryRequiredException: $message';
}

/// [R7-P4.4E.11C.0C §26] 계정 lifecycle bootstrap 판정.
///
///   `UNKNOWN` 을 `none` 으로 접지 않는다(§27) — 삭제 미완료 가능성이
///   있는 상태에서 조용히 로그아웃하면 사용자는 끝낼 방법을 잃는다.
enum DeletionRecoveryState {
  /// 삭제 진행 중이 아니다.
  none,

  /// tombstone 이 있다 — 재개 화면으로 가야 한다.
  required,

  /// 판정 자체를 못 했다(네트워크·권한·알 수 없음).
  unknown,
}

/// [판정280 B280-02] 카카오 계정이 비밀번호 탈퇴 경로로 들어왔을 때(KG 재확인으로 보낸다).
const String kKakaoDeletionNeedsKgMessage = '카카오로 가입한 계정은 휴대폰 본인확인으로 탈퇴해요.';

/// [판정280 B280-02] 삭제 재확인 증명(10분)이 없거나 지났다.
const String kDeletionReauthExpiredMessage = '본인확인 후 시간이 지났어요. 본인확인을 다시 하고 탈퇴를 이어가 주세요.';

class AuthService {
  final FirebaseAuth _auth = FirebaseAuth.instance;
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;

  /// [R7-P4.4E.11C.0C §16·§17] 삭제 재개 대상인가 — **서버가 판정한다.**
  ///
  ///   tombstone 컬렉션은 클라이언트 read 가 차단되어 있다. rules 를
  ///   넓히지 않고 self-only callable 로 최소 사실만 읽는다.
  ///   실패를 `none` 으로 바꾸지 않는다(§27).
  Future<DeletionRecoveryState> getDeletionRecoveryState() async {
    try {
      final data = await AlfitApi.instance.profile.getAccountDeletionRecoveryState({});
      return data['deletionInProgress'] == true
          ? DeletionRecoveryState.required
          : DeletionRecoveryState.none;
    } catch (e) {
      debugPrint('⚠️ 삭제 재개 상태 확인 실패: $e');
      return DeletionRecoveryState.unknown;
    }
  }

  // 현재 사용자 스트림
  Stream<User?> get authStateChanges => _auth.authStateChanges();

  // 현재 사용자
  User? get currentUser => _auth.currentUser;

  // 로그인 (아이디 기반)
  Future<UserModel?> signIn(String username, String password) async {
    // 로그인 화면은 항상 로그아웃 상태에서 도달하므로 사전 signOut() 불필요.
    // 과거에 있던 signOut() 호출은 authStateChanges(null) 이벤트를 발생시켜
    // UserProvider의 _isLoading을 리셋하는 부작용이 있었음 → 제거.
    try {
      // Firebase Auth는 이메일 기반이지만, 이 앱은 사용자에게 이메일을 노출하지 않는다.
      // 회원가입 시 signUp()이 '$username@ALfit-system.com' 패턴으로 가상 이메일을 생성하므로
      // 로그인 시 CF 호출 없이 동일 패턴으로 직접 계산 가능 → cold-start 1-3초 제거.
      // (기존 callableGetEmailByUsername CF는 이 값을 Firestore에서 조회해 반환하던 것과 동일)
      final email = '$username@ALfit-system.com';

      // 1. Firebase Auth 로그인
      UserCredential result = await _auth.signInWithEmailAndPassword(
        email: email,
        password: password,
      );

      if (result.user != null) {
        // 3. Firestore에서 최신 사용자 정보 가져오기
        DocumentSnapshot doc = await _firestore
            .collection('users')
            .doc(result.user!.uid)
            .get();

        if (doc.exists) {
          final data = doc.data() as Map<String, dynamic>;

          // [12-06 감사7 F7-02] 판정은 카카오 로그인과 같은 한 벌(LoginGate.fromMap) — 탈퇴 진행 중(deleting)을
          //   이용 차단·기한 없는 제한보다 **먼저** 본다(판정280 B280-02 · 서버 srvAccountStateVerdict 순서).
          //   예전에는 이 경로만 차단부터 봐서 세션을 끊었다 → 차단된 계정은 탈퇴를 끝낼 길을 잃었다.
          //   차단 문구('계정 이용 차단 … 해제 전까지' · 판정156 Q4)·옛 가입 미완료·거절·제한 문구는 LoginGate 가 같은 문장으로 낸다.
          final verdict = LoginGate.fromMap(data);
          if (verdict.signsOut) {
            await _auth.signOut();
            throw Exception(verdict.message ?? '로그인할 수 없는 계정 상태예요.');
          }

          // 4. 마지막 로그인 시간 업데이트(탈퇴 진행 중은 그대로 반환 → _loadUserData 가 삭제 재개로 보낸다)
          if (verdict.allowed) {
            await _firestore.collection('users').doc(result.user!.uid).update({
              'lastLoginAt': FieldValue.serverTimestamp(),
            });
          }

          return UserModel.fromMap(
            data,
            result.user!.uid,
          );
        } else {
          // [R7-P4.4E.11C.0C §2·§15·§28] user 문서가 없다는 사실만으로
          //   signOut 하면, 삭제가 마지막 Auth 단계에서 멈춘 계정은
          //   **삭제를 끝낼 경로를 영구히 잃는다**(로그인 → 로그아웃 루프).
          //   그래서 먼저 서버에 재개 대상인지 묻는다.
          //
          //   tombstone 이 없으면 기존 동작을 그대로 둔다(§28) — 그쪽은
          //   삭제가 아니라 프로필 부재/손상 처리다.
          final recovery = await getDeletionRecoveryState();
          if (recovery != DeletionRecoveryState.none) {
            // [§27·§51] UNKNOWN 도 세션을 유지한다 — 삭제 미완료 가능성을
            //   "삭제 아님"으로 접지 않는다.
            throw const DeletionRecoveryRequiredException();
          }
          // [F-01-1 FIX] Auth 세션이 열린 채로 throw하면 앱이 인증된 고아 세션 상태로 남음
          //   → signOut()으로 Auth 세션 정리 후 예외 발생
          await _auth.signOut();
          throw Exception('사용자 정보를 찾을 수 없습니다.');
        }
      }
      return null;
      
    } on FirebaseAuthException catch (e) {
      // 이 API 의 코드 안에서: 없음 = user-not-found · 입력 거절 = wrong-password/invalid-credential · 권한 = user-disabled.
      final err = ApiError.from(e);
      String message = '로그인에 실패했습니다.';
      if (err.isNotFound || err.isInvalid) {
        message = '아이디 또는 비밀번호가 올바르지 않습니다.';
      } else if (err.isDenied) {
        message = '비활성화된 계정입니다.';
      } else if (e.code == 'invalid-email') {
        message = '계정 정보에 문제가 있습니다.';
      } else if (e.code == ApiCode.tooManyRequests) {
        message = '너무 많은 로그인 시도가 있었습니다.\n잠시 후 다시 시도해주세요.';
      } else if (e.code == ApiCode.networkRequestFailed) {
        message = '네트워크 연결을 확인해주세요.';
      }
      throw Exception(message);

    } on FirebaseException catch (e) {
      // Firestore 예외 (블랙리스트·상태 조회 중 발생 가능)
      debugPrint('❌ [signIn] FirebaseException: ${e.code} / ${e.message}');
      String message;
      if (ApiError.from(e).isDenied) {
        message = '인증이 만료되었습니다. 다시 시도해주세요.';
      } else if (e.code == ApiCode.unavailable || e.code == ApiCode.networkRequestFailed) {
        message = '네트워크 연결을 확인해주세요.';
      } else {
        message = '로그인 중 오류가 발생했습니다.';
      }
      throw Exception(message);

    } catch (e) {
      // 내부에서 의도적으로 throw한 Exception은 그대로 전파 (메시지가 이미 사용자 친화적)
      debugPrint('❌ [signIn] 알 수 없는 오류: $e');
      if (e is Exception) rethrow;
      throw Exception('로그인 중 오류가 발생했습니다.');
    }
  }

  /// [ALFIT-AUTH-KAKAO-ONBOARDING.1 · §2.1/§2.5] 서버가 발급한 custom token 으로 로그인한다(카카오 등).
  ///
  ///   토큰은 claims 가 없다. 로그인 뒤 users 문서를 읽어 아이디 로그인과 **같은 판정**
  ///   ([LoginGate] — AS:113-158 과 1:1)을 한다. 차단·옛 가입 미완료·거절·기간 제한이면 세션을 끊고 문장으로 throw,
  ///   탈퇴 진행 중은 세션 유지 + 그대로 반환
  ///   (`_loadUserData` 가 삭제 재개로 보낸다), 문서가 없으면 삭제 재개 여부를 서버에 묻는다(signIn 과 같다).
  Future<UserModel?> signInWithCustomToken(String customToken) async {
    try {
      final result = await _auth.signInWithCustomToken(customToken);
      final uid = result.user?.uid;
      if (uid == null) return null;
      final doc = await _firestore.collection('users').doc(uid).get();
      if (!doc.exists) {
        final recovery = await getDeletionRecoveryState();
        if (recovery != DeletionRecoveryState.none) {
          throw const DeletionRecoveryRequiredException();
        }
        // 서버가 문서를 만든 뒤에만 토큰을 준다(§2.5 전제). 문서가 없으면 고아 세션 — 정리하고 알린다.
        await _auth.signOut();
        throw Exception('가입 정보를 확인하지 못했어요. 잠시 후 다시 시도해 주세요.');
      }
      final data = doc.data()!;
      final verdict = LoginGate.fromMap(data);
      if (verdict.signsOut) {
        await _auth.signOut();
        throw Exception(verdict.message ?? '로그인할 수 없는 계정 상태예요.');
      }
      if (verdict.allowed) {
        await _firestore.collection('users').doc(uid).update({
          'lastLoginAt': FieldValue.serverTimestamp(),
        });
      }
      return UserModel.fromMap(data, uid);
    } on FirebaseAuthException catch (e) {
      debugPrint('❌ [signInWithCustomToken] ${e.code}');
      throw Exception(e.code == ApiCode.networkRequestFailed
          ? '네트워크 연결을 확인해주세요.'
          : '로그인하지 못했어요. 다시 시도해 주세요.');
    } on FirebaseException catch (e) {
      debugPrint('❌ [signInWithCustomToken] FirebaseException: ${e.code}');
      throw Exception(e.code == ApiCode.unavailable
          ? '네트워크 연결을 확인해주세요.'
          : '로그인 중 오류가 발생했습니다.');
    }
  }

  /// [ALFIT-AUTH-KAKAO-ONBOARDING.1 · §2.9] 외부 로그인 수단(카카오 SDK) 로그아웃 훅.
  ///   `KakaoAuthService.install()` 이 설정한다. 실패해도 Firebase 로그아웃을 막지 않는다.
  static Future<void> Function()? providerSignOutHook;

  /// [판정280 B280-02] 외부 로그인 수단 앱 연결 해제 훅(카카오 unlink). 서버 Final 이 'ALLOWED' 일 때만 부른다.
  static Future<void> Function()? providerUnlinkHook;

  // 로그아웃
  //
  // [showToast] 사용자가 의도적으로 로그아웃한 경우에만 true (기본값).
  // 고아 Auth 세션 정리(_loadUserData orphan path), 임시 세션 정리(비밀번호 재설정) 등
  // 내부 정리 목적 호출 시 false를 전달해 토스트를 억제한다.
  Future<void> signOut({bool showToast = true}) async {
    try {
      final uid = _auth.currentUser?.uid;
      final fs = FirestoreService();
      fs.invalidateGlobalTOLimitCache();
      if (uid != null) fs.invalidateAdminTOLimitCache(uid);
      await _auth.signOut();
      // [ALFIT-AUTH-KAKAO-ONBOARDING.1] 카카오 SDK 토큰도 정리한다(best-effort · 연결은 유지).
      final hook = providerSignOutHook;
      if (hook != null) {
        try { await hook(); } catch (e) { debugPrint('⚠️ 외부 로그인 로그아웃 실패(무시): $e'); }
      }
      if (showToast) ToastHelper.showInfo('로그아웃되었습니다.');
    } catch (e) {
      throw Exception('로그아웃 중 오류가 발생했습니다.');
    }
  }

  // 사용자 정보 가져오기
  // [F-01-1 restore path] doc.exists==false → null 반환 (호출자가 고아 세션 처리)
  // 네트워크·파싱 예외는 rethrow → _loadUserData catch가 처리 (null과 구별 가능)
  Future<UserModel?> getUserData(String uid) async {
    try {
      DocumentSnapshot doc =
          await _firestore.collection('users').doc(uid).get();

      if (doc.exists) {
        return UserModel.fromMap(
          doc.data() as Map<String, dynamic>,
          uid,
        );
      }
      return null; // users 문서 없음 — 고아 Auth session 가능성
    } catch (e) {
      debugPrint('사용자 정보 가져오기 실패: $e');
      rethrow; // 네트워크·파싱 오류는 호출자(_loadUserData)에서 처리
    }
  }

  // ⭐ NEW: 비밀번호 재설정 이메일 발송
  /// @deprecated 시스템 이메일 체계([username]@ALfit-system.com)와 호환되지 않음.
  /// 비밀번호 찾기는 Cloud Functions sendPasswordResetCode 방식으로 처리됨
  Future<void> sendPasswordResetEmail(String email) async {
    try {
      await _auth.sendPasswordResetEmail(email: email);
      ToastHelper.showSuccess('비밀번호 재설정 이메일이 발송되었습니다.');
    } on FirebaseAuthException catch (e) {
      String message = '이메일 발송에 실패했습니다.';
      if (e.code == 'invalid-email') {
        message = '유효하지 않은 이메일 형식입니다.';
      } else if (ApiError.from(e).isNotFound) {
        message = '등록되지 않은 이메일입니다.';
      }
      throw Exception(message);
    } catch (e) {
      if (e is Exception) rethrow;
      throw Exception('이메일 발송 중 오류가 발생했습니다.');
    }
  }

  // ⭐ NEW: 계정 삭제
  /// 비밀번호 재인증 후 계정 삭제
  /// returns null on success, error message string on failure
  // ══════════════════════════════════════════════════════════════════
  // 탈퇴 시 개인정보 처리 법령 근거 (2024년 기준)
  //
  // [즉시 파기 의무 — 개인정보보호법 제21조]
  //   보유 목적이 달성되거나 회원이 동의를 철회(탈퇴)한 경우 지체 없이 파기.
  //   단, 아래 법령에서 별도 보존 의무를 정한 경우는 해당 기간까지 예외.
  //   대상: users 문서, Storage 파일(신분증·통장), notifications,
  //         worker_locations, idCardAccessRequests
  //
  // [3년 보존 의무 — 근로기준법 제42조 + 시행령 제22조]
  //   근로계약서, 임금대장, 임금 계산 기초 서류, 출퇴근 기록 → 3년 보존.
  //   대상: attendance(완료·결근 기록), applications(급여 데이터 포함),
  //         employment_contracts
  //
  // [5년 보존 의무 — 국세기본법 제85조의3 / 소득세법 제143조]
  //   원천징수 관련 지급명세서 → 5년 보존.
  //   대상: applications의 wageDetail(세금 공제 내역)
  //
  // [익명화 처리 — 개인정보보호법 제21조 + 업계 관행]
  //   법령 보존 의무는 없으나 서비스 연속성(리뷰 통계, 사업주 이력)을 위해
  //   삭제 대신 개인 식별자만 "탈퇴한 회원"으로 대체.
  //   카카오·당근마켓·크몽 등 동일 방식 채택.
  //   대상: monthly_reviews(targetUserName), review_requests(workerName)
  //
  // [점검 TODO]
  //   - 보존 기간(3년/5년) 경과 후 자동 파기 Cloud Scheduler 미구현.
  //     → Cloud Functions에서 createdAt 기준 만료 레코드 정기 삭제 필요.
  //   - attendance/applications 내 applicantName, phone 등 식별자는
  //     법령 보존 기간 중 마스킹 없이 유지. 기간 종료 시 파기 필요.
  // ══════════════════════════════════════════════════════════════════
  Future<String?> deleteAccountWithPassword(String password) async {
    try {
      final user = _auth.currentUser;
      if (user == null) return '로그인이 필요합니다';
      // [ALFIT-AUTH-KAKAO-ONBOARDING.1 · §2.9 · B277-06 · 판정280 B280-02] 카카오(custom token) 계정은
      //   비밀번호가 없다. 비밀번호 재인증으로 흉내 내지 않고, 작업·UID 에 묶인 KG 재확인 화면
      //   (DeletionReauthScreen → deleteAccountAfterKgProof)으로 보낸다.
      if (user.email == null) {
        return kKakaoDeletionNeedsKgMessage;
      }

      // 1. 재인증
      final credential = EmailAuthProvider.credential(
        email: user.email!,
        password: password,
      );
      await user.reauthenticateWithCredential(credential);

      // 2~. 같은 삭제 파이프라인(PreData → Applications → Final) — KG 재확인 경로와 공유한다.
      return await _runDeletionPipeline();
    } on FirebaseAuthException catch (e) {
      if (ApiError.from(e).isInvalid) return '비밀번호가 일치하지 않습니다';
      if (e.code == ApiCode.tooManyRequests) return '시도 횟수를 초과했습니다. 잠시 후 다시 시도해주세요';
      // [12-06 감사7 F7-10] 영문 오류 코드를 보이지 않는다(기록은 debugPrint).
      debugPrint('❌ 계정 삭제 재인증 실패: ${e.code}');
      if (e.code == ApiCode.networkRequestFailed) return '네트워크 연결을 확인해주세요.';
      return '계정 삭제에 실패했습니다. 잠시 후 다시 시도해주세요';
    } catch (e) {
      debugPrint('❌ 계정 삭제 실패: $e');
      return '계정 삭제 중 오류가 발생했습니다';
    }
  }

  /// [판정280 B280-02] 카카오 계정 탈퇴 — KG 재확인(서버 `deletionReauthProofs/{uid}` 10분) **뒤에만** 부른다.
  ///
  ///   비밀번호 경로와 **같은** 삭제 파이프라인(`_runDeletionPipeline`)을 쓴다 — 새 삭제 구현 0.
  ///   증명이 없거나 지났으면 서버가 `DELETION_REAUTH_REQUIRED` 로 PreData 를 거절한다(auth_time 만으로 통과 0).
  ///   users 문서가 이미 없는 삭제 재개(S3)도 같은 길이다 — 이 함수는 users 문서를 읽지 않는다.
  Future<String?> deleteAccountAfterKgProof() async {
    final user = _auth.currentUser;
    if (user == null) return '로그인이 필요합니다';
    if (user.email != null) {
      // 비밀번호 계정은 기존 재인증 경로를 쓴다(서버 reauthMethod 'password').
      return '이 계정은 비밀번호로 본인확인을 해요.';
    }
    return _runDeletionPipeline();
  }

  /// [판정281 C281-01] 이번 파이프라인 실행에서 BEGIN(PreData)이 성공했는가.
  bool _deletionBegun = false;

  /// 삭제 파이프라인 — 재확인(비밀번호 또는 KG)을 마친 호출자만 부른다.
  ///
  ///   [판정281 C281-01] 실패로 끝나면 앱의 삭제 복구 gate 를 서버 사실과 맞춘다:
  ///   BEGIN(PreData) 이 성공한 뒤의 실패(정리 실패 · Final 미완료 · 증명 만료 · 응답 불명)는 서버가 이미
  ///   deleting 이므로 곧바로 복구 상태로, BEGIN 전/응답 불명 실패는 서버 복구 상태를 물어 결정한다.
  ///   복구 상태가 되면 UserProvider 가 일반 화면을 모두 걷어내고 삭제 재개 화면만 남긴다(뒤로 일반 화면 0).
  ///   BEGIN 전 실패이고 서버도 삭제중이 아니면(none) 일반 화면 복귀를 그대로 둔다.
  Future<String?> _runDeletionPipeline() async {
    _deletionBegun = false;
    _deletionPipelineRunning = true;
    try {
      final err = await _runDeletionPipelineSteps();
      if (err != null) await syncDeletionGateAfterFailure(begun: _deletionBegun);
      return err;
    } finally {
      _deletionPipelineRunning = false;
    }
  }

  /// [12-06 감사7 F7-05] 이 기기에서 삭제 파이프라인이 도는 중 — 그동안 다른 호출이 '탈퇴 진행 중'으로 거절돼도
  ///   화면을 재개 화면으로 바꾸지 않는다(파이프라인이 끝나며 성공=로그아웃 · 실패=복구 gate 를 스스로 맞춘다).
  static bool _deletionPipelineRunning = false;
  static bool get deletionPipelineRunning => _deletionPipelineRunning;

  /// [판정281 C281-01] 실패 뒤 복구 gate 판정 — BEGIN 이 됐으면 required, 아니면 서버에 묻는다(unknown 은 그대로 unknown).
  static Future<DeletionRecoveryState> deletionGateAfterFailure({
    required bool begun,
    required Future<DeletionRecoveryState> Function() query,
  }) async {
    if (begun) return DeletionRecoveryState.required;
    return query();
  }

  /// [판정281 C281-01] 판정 결과가 none 이 아니면 앱 gate(UserProvider)를 복구 상태로 바꾼다.
  static Future<void> syncDeletionGateAfterFailure({
    required bool begun,
    Future<DeletionRecoveryState> Function()? query,
  }) async {
    final s = await deletionGateAfterFailure(
        begun: begun, query: query ?? () => AuthService().getDeletionRecoveryState());
    if (s != DeletionRecoveryState.none) deletionRecoveryHook?.call(s);
  }

  /// [판정281 C281-01] 삭제가 시작된 뒤 실패를 앱 gate 에 알리는 훅 — UserProvider.initialize 가 설치한다.
  static void Function(DeletionRecoveryState state)? deletionRecoveryHook;

  /// 삭제 파이프라인 단계(PreData → Applications → Final). 내용·순서는 예전 deleteAccountWithPassword 그대로.
  Future<String?> _runDeletionPipelineSteps() async {
    try {

      // [BUG-수정] A-M-1: FCM 토큰을 Firestore users 문서 삭제 전에 제거
      // 삭제 후 clearToken() 호출 시 users 문서가 없어 update() 오류 발생하던 문제 수정
      await FCMService().clearToken();

      // 3-pre~3-pre3/3-pre6/3-pre7: 개인정보 익명화 & 연관 문서 삭제
      // [CF-MIGRATED 2026-07-15] callableDeleteAccountPreData CF 이전 (병렬 처리)
      //   · review_requests workerId 익명화 (SEC-88)
      //   · monthly_reviews targetUserId/reviewerId 익명화 (SEC-92)
      //   · idCardAccessRequests 전체 삭제 (SEC-93)
      //   · trust_score_history userId 익명화 (WARN-AUTH-01)
      //   · member_invitations 삭제 + invitedBy 익명화 (WARN-AUTH-02)
      // Admin SDK → 각 컬렉션 LIST isSuperAdmin only 규칙 우회
      try {
        final data = await AlfitApi.instance.profile.deleteAccountPreData({});
        final failed = List<String>.from(data['failedOps'] as List? ?? []);
        if (failed.isNotEmpty) debugPrint('⚠️ 계정 삭제: 사전정리 일부 실패 ($failed)');
      } on FirebaseFunctionsException catch (e) {
        // [R7-P4.4E.11C.0C.0a §9·§10·§103] PreData 는 더 이상 "사전정리"가
        //   아니다. **BEGIN DELETION** 이다 — 이 호출이 서버에서 deletion
        //   freeze(tombstone + accountStatus:"deleting")를 commit 한다.
        //
        //   예전에는 네트워크 오류를 best-effort 로 넘기고 Applications·
        //   Final 로 계속 갔다. freeze 가 선 적도 없는데 cleanup 과
        //   identity 파괴를 진행하는 셈이고, 그 창에서 다른 기기가 만든
        //   새 지원·확정이 cleanup 을 빠져나간다.
        //
        //   그래서 PreData 실패는 **파이프라인 전체 중단**이다. 어떤 코드든
        //   구분하지 않는다 — freeze 가 섰는지 모르는 상태로 앞으로 가지
        //   않는다. 사용자는 같은 흐름을 다시 시도하면 되고, freeze 는
        //   멱등이므로 재시도가 안전하다.
        debugPrint('⚠️ 계정 삭제: BEGIN(PreData) 실패 [${e.code}] — 중단');
        // [판정280 B280-02] 카카오 계정의 본인확인 증명(10분)이 없거나 지났다 — 다시 본인확인하게 한다.
        if (isDeletionReauthRequired(e)) return kDeletionReauthExpiredMessage;
        // [12-06 감사7 F7-04] 차단 사유(미지급 급여·서명 대기 계약·대표 사업장 등)는 서버 문장 그대로 — 사용자가 풀 일.
        if (deletionBlockMessageOf(e) case final block?) return block;
        return '탈퇴 처리를 시작할 수 없습니다. 잠시 후 다시 시도해 주세요.';
      } catch (e) {
        debugPrint('⚠️ 계정 삭제: BEGIN(PreData) 실패 — 중단: $e');
        return '탈퇴 처리를 시작할 수 없습니다. 잠시 후 다시 시도해 주세요.';
      }

      // [판정281 C281-01] 여기까지 왔으면 서버가 BEGIN(tombstone + accountStatus:deleting)을 commit 했다.
      _deletionBegun = true;

      // 3-pre4. applications 활성 상태 → CANCELED + attendance scheduled → absent
      // [CF-MIGRATED 2026-07-15] callableDeleteAccountApplications CF 이전
      //   · applications LIST는 기존 isUser() 직접 쿼리 → rules 차단됨 (isSuperAdmin only)
      //   · CONFIRMED/CONTRACT_PENDING → CANCELED는 USER update 규칙 불허 → CF Admin SDK 필요
      //   · CF가 한 번의 배치로 모두 처리 후 pendingToIds/confirmedApps 반환
      try {
        await AlfitApi.instance.profile.deleteAccountApplications({});
      } on FirebaseFunctionsException catch (e) {
        // [R7-P4.4E.11C.0C.0a §13] 예전 주석은 "Applications 실패로 Auth
        //   삭제를 막으면 영구 탈퇴 불가 위험" 이라며 계속 진행했다. 그
        //   판단이 지원서·확정 근무를 주인 없이 남기는 경로였다.
        //
        //   이제 그 걱정은 해소됐다 — freeze 가 이미 서 있으므로 새 사실이
        //   자라지 않고, 재시도가 멱등이다. 영구 탈퇴 불가가 아니라
        //   **다시 시도하면 수렴**한다. 그리고 Final 은 클라이언트를 믿지
        //   않고 residual 을 직접 세므로, 여기서 계속 가도 Final 이 막는다.
        //   그래도 호출을 멈추는 쪽이 정직하다 — 실패를 알고도 다음 단계로
        //   넘기지 않는다.
        debugPrint('⚠️ 계정 삭제: applications 정리 실패 [${e.code}] — 중단');
        return '탈퇴 처리 중 정리 단계가 완료되지 않았습니다. 다시 시도해 주세요.';
      } catch (e) {
        debugPrint('⚠️ 계정 삭제: applications/attendance 정리 실패 — 중단: $e');
        return '탈퇴 처리 중 정리 단계가 완료되지 않았습니다. 다시 시도해 주세요.';
      }

      // [CF-MIGRATED 2026-08-10] callableDeleteAccountFinal:
      //   users 문서 삭제 → Storage(users/) 정리 → notifications 정리
      //   → BUSINESS_ADMIN: adminIds array-contains 쿼리로 복수 사업장 전체 처리
      //   → Firebase Auth 삭제(Admin SDK) — 마지막에 실행해 재시도 가능
      // [M-01 fix] businessId 단수 → adminIds array-contains 쿼리 (복수 사업장 모두 처리)
      // [판정280 B280-02 · server_api_1 §5A] 카카오 연결 해제 범위 — 서버가 Final 성공 응답으로 알려 준다.
      String? providerUnlink;
      try {
        final finalData = await AlfitApi.instance.profile.deleteAccountFinal({});

        // [R7-P4.4E.11C §29·§33·§69] 서버가 "미완료"로 답할 수 있다.
        //
        //   계정 소유 Storage 정리가 끝나지 않으면 서버는 user 문서도 Auth 도
        //   지우지 않고 `{success:false, partial:true, reason:...}` 을 준다.
        //   예전에는 이 응답을 **읽지 않고** 바로 signOut 했다 — 사용자에게는
        //   탈퇴가 끝난 것처럼 보이고, 실제로는 민감 파일이 남은 계정이
        //   그대로 살아 있었다.
        //
        //   [§33·§71] 그래서 미완료일 때는 signOut·로컬 정리·화면 이동을
        //   모두 하지 않는다. 세션을 유지한 채 재시도할 수 있게 둔다.
        if (finalData['success'] != true) {
          final reason = finalData['reason'] as String? ?? '';
          debugPrint('⚠️ 계정 삭제 미완료: $reason');
          // [§69] "탈퇴 완료"로 읽힐 문구를 쓰지 않는다.
          return '탈퇴가 완료되지 않았습니다. 데이터 정리를 마치려면 다시 시도해 주세요.';
        }
        final pu = finalData['providerUnlink'];
        providerUnlink = pu is String ? pu : null;
      } on FirebaseFunctionsException catch (e) {
        // [BUG-AUTH FIX] 응답 유실(deadline-exceeded/unavailable): 서버에서 Auth 계정 삭제가
        //   완료됐을 가능성 → 로컬 세션 강제 정리 (permission-denied 루프 / 유효 JWT 방치 방지)
        // 'internal'·'failed-precondition': CF 의도적 실패 → Auth 미삭제이므로 세션 유지
        if (e.code != ApiCode.internal && e.code != ApiCode.failedPrecondition) {
          // [12-06 감사7 F7-01] 결과 모름 — 무조건 signOut 하면 Auth 가 **안** 지워진 경우 삭제 재개 화면이
          //   세션 없이 열려 재시도할 수 없다. Auth 계정이 실제로 사라졌는지 확인하고 갈린다:
          //   사라짐 = 탈퇴 완료(세션 정리 · 성공) · 살아 있음/모름 = 세션 유지 → 복구 화면에서 다시 시도.
          if (await _authAccountGone()) {
            await _auth.signOut().catchError((_) {});
            return null;
          }
        }
        rethrow;
      }

      // [판정280 B280-02] 'ALLOWED' 일 때만 카카오 앱 연결을 끊는다(best-effort). 'KEEP_OTHER_ROLE' 이면
      //   같은 카카오로 다른 역할 계정이 살아 있으므로 끊지 않는다(끊으면 그 계정의 카카오 로그인이 막힌다).
      if (providerUnlink == 'ALLOWED') {
        final unlink = providerUnlinkHook;
        if (unlink != null) {
          try { await unlink(); } catch (e) { debugPrint('⚠️ 카카오 연결 해제 실패(무시): $e'); }
        }
      }

      // CF에서 Firebase Auth 계정 삭제 완료 → 로컬 세션 정리
      await _auth.signOut();

      return null; // 성공
    } on FirebaseFunctionsException catch (e) {
      if (isDeletionReauthRequired(e)) return kDeletionReauthExpiredMessage;
      debugPrint('❌ 계정 삭제 실패: ${e.code}');
      return '계정 삭제 중 오류가 발생했습니다';
    } catch (e) {
      debugPrint('❌ 계정 삭제 실패: $e');
      return '계정 삭제 중 오류가 발생했습니다';
    }
  }

  /// [12-06 감사7 F7-01] 이 기기 세션의 Auth 계정이 서버에서 지워졌는가 — reload 가 계정 없음·비활성으로 실패하면 true.
  ///   세션이 이미 없으면 true. 네트워크 등으로 확인하지 못하면 false(세션을 지키고 복구 화면에서 다시 시도).
  Future<bool> _authAccountGone() async {
    final u = _auth.currentUser;
    if (u == null) return true;
    try {
      await u.reload();
      return false;
    } on FirebaseAuthException catch (e) {
      return e.code == ApiCode.userNotFound || e.code == ApiCode.userDisabled;
    } catch (_) { // err-ok: 확인 못 함 = '지워졌다고 단정하지 않음'(세션 유지 → 탈퇴 재개 화면에서 다시 시도) · 오류를 숨기지 않고 상위가 원래 예외를 rethrow
      return false;
    }
  }

  /// 서버가 '최근 본인확인 증명 없음/만료' 로 거절했는가(server_api_1 §5).
  static bool isDeletionReauthRequired(Object e) {
    if (e is! FirebaseFunctionsException) return false;
    final d = e.details;
    return d is Map && d['reason'] == 'DELETION_REAUTH_REQUIRED';
  }

  /// [판정280 B280-02] 서버의 삭제 재확인 방식 — 'password' | 'kakao_kg' | null(모름).
  ///   모르면(읽기 실패 · 옛 서버) 호출자가 Auth 정보로 보수적으로 고른다 — 비밀번호 없는 계정에
  ///   비밀번호를 묻지 않는다.
  Future<String?> getDeletionReauthMethod() async {
    try {
      final m = (await AlfitApi.instance.profile.getAccountDeletionRecoveryState({}))['reauthMethod'];
      return (m == 'password' || m == 'kakao_kg') ? m as String : null;
    } catch (e) { // err-ok: J14 실패 = null(모름) 보존 — 호출부(main 삭제 재개)는 null 이면 기존 추정(Auth 이메일 유무)을 그대로 쓴다 · 서버가 재확인 최종 판정
      debugPrint('⚠️ 삭제 재확인 방식 확인 실패: $e');
      return null;
    }
  }
  /// ⭐ 비밀번호 변경
  Future<bool> changePassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    try {
      final user = _auth.currentUser;
      if (user == null || user.email == null) {
        ToastHelper.showError('로그인이 필요합니다');
        return false;
      }
      
      // 1. 현재 비밀번호로 재인증
      final credential = EmailAuthProvider.credential(
        email: user.email!,
        password: currentPassword,
      );
      await user.reauthenticateWithCredential(credential);
      
      // 2. 비밀번호 변경
      await user.updatePassword(newPassword);

      // 3. [AUTH-M1] 다른 기기 세션 무효화 — best-effort (실패해도 비밀번호 변경은 유효)
      try {
        await AlfitApi.instance.auth.revokeUserSession();
      } catch (e) {
        debugPrint('⚠️ [changePassword] revokeUserSession 실패: $e');
      }

      return true;
    } on FirebaseAuthException catch (e) {
      String message = '비밀번호 변경에 실패했습니다';
      if (ApiError.from(e).isInvalid) {
        message = '현재 비밀번호가 일치하지 않습니다';
      } else if (e.code == 'weak-password') {
        message = '새 비밀번호가 너무 약합니다';
      } else if (e.code == ApiCode.requiresRecentLogin) {
        message = '보안을 위해 다시 로그인해주세요';
      }
      ToastHelper.showError(message);
      return false;
    } catch (e) {
      debugPrint('❌ 비밀번호 변경 실패: $e');
      ToastHelper.showError(actionErrorMessage(e, fallback: '비밀번호 변경 중 오류가 발생했습니다'));
      return false;
    }
  }

  /// 로그인 차단 안내 — 제한 출처(`restrictionSource`)에 맞춰 말한다.
  ///
  ///   [E1-RESTRICT] 해제 시각은 **KST 날짜·시각**(기기 시간대 무관). 판정은 호출부의 절대 시각 비교다.
  ///   [.57] 예전에는 출처와 무관하게 늘 '노쇼로 인해'라고 했다. 노쇼 제재를 리셋해도 남는
  ///   관리자 수동 제한(manual)·영구 제한(permanent)까지 노쇼 탓으로 말했다. 출처가 없거나(원장 이전)
  ///   auto 이면 예전 노쇼 문구 그대로, 그 밖(legacy·unverified)은 사유를 단정하지 않는다.
  static String restrictionLoginMessage(DateTime restrictedDate, String? source) {
    // 9999년이면 사실상 영구 제한. [.58] 서버 경계(KST 9999-01-01)도 본다 — GMT 기기에서는 영구 값이 9998년이다.
    final isPermanent = restrictedDate.year >= 9999 || RestrictionPolicy.isPermanent(restrictedDate, source);
    // [.58] 출처가 없으면(원장 이전 문서) 노쇼라고 단정하지 않는다 — 지원 거절 서버 문구 후보(APL)와 같은 원칙.
    final isNoShow = source == 'auto';
    if (isPermanent) {
      // 자동(노쇼) 제한은 영구가 되지 않는다(원장: 사건+1일). 영구는 사유를 단정하지 않는다.
      // [DU582b · 판정156 Q4] 기한 없는 제한 = '이용 제한(기한 없음)'('영구 제한' 0 · 공고 상세 · 지원 준비 화면 · 운영자 S052 와 같은 말).
      return '이용 제한(기한 없음) 상태예요.\n해제를 원하시면 고객센터에 문의해 주세요.';
    }
    final kst = FormatHelper.formatKstDateTimeKorean(restrictedDate);
    final reason = isNoShow ? '노쇼로 인해 ' : (source == 'manual' ? '관리자 조치로 ' : '');
    // [DU582b] 해요체(공고 상세 '…까지 이용이 제한돼요'와 같은 말 · 판정156 어투) · 노쇼 기간 '1일' → '24시간'(F156-LIMIT-DURATION).
    // [DU582c · 판정171 §4] 앱에 없는 '문의하기 메뉴' 안내 줄은 지운다 — 다른 문의 채널 · 절차를 만들지 않는다(이의 경로 = F156/DISPUTE OPEN). 노쇼 갈래 줄은 그대로(앞 줄 끝에 붙던 줄바꿈을 그 줄 앞으로 옮김).
    return '$reason$kst(한국시간)까지 이용이 제한돼요.'
        '${isNoShow ? '\n(최근 90일 3회 이상 노쇼 시 24시간 제한)' : ''}';
  }

  /// [DOC-DEV-ROLLOUT.9] 재가입 제한 안내(옛 외국인 가입 확정에서 시작 · 지금은 새 가입 signup_api 가 쓴다).
  ///
  ///   서버는 구조화된 사유·종료 시각 없이 문장만 준다 —
  ///   영구 제한("…영구 제한된 계정입니다.")과 탈퇴 후 기간 제한("탈퇴 후 1개월이 지난 후…").
  ///   그 두 문장만 알아보고, 날짜·기간은 앱에서 만들지 않는다(종료 시각을 받지 않았다).
  ///   서버가 영구라고 말하지 않으면 영구라고 하지 않는다. 그 밖은 사실만 말하는 일반 문구다.
  ///   로그인 전 화면에서 갈 수 있는 문의 경로가 없어 문의 안내는 넣지 않는다.
  static String signupRestrictionMessage(String? serverMessage) {
    final m = serverMessage ?? '';
    if (m.contains('영구 제한')) return '현재 이 계정은 재가입할 수 없어요.';
    if (m.contains('탈퇴 후')) {
      return '탈퇴 후 재가입 제한 기간이라 아직 가입할 수 없어요.\n제한 기간이 지나면 다시 가입할 수 있어요.';
    }
    return '가입이 제한된 계정이에요.';
  }

  // [M-3] 아이디 찾기 (이름 + 전화번호) — callableFindUsername CF 경유 (PII 노출 차단)
  // [AUTH-FIX §4] 복수 계정 지원 — 동일 이름+전화번호에 복수 계정 존재 시 전체 반환.
  // 반환: [{username, role}] — 빈 리스트 = 찾을 수 없음, 오류 시 빈 리스트
  Future<List<Map<String, String>>> findUsername({
    required String name,
    required String phone,
  }) async {
    try {
      return parseFindUsernameResponse(
          await AlfitApi.instance.auth.findUsername({'name': name, 'phone': phone}));
    } catch (e) {
      debugPrint('❌ 아이디 찾기 실패: $e');
      ToastHelper.showError('아이디 찾기 중 오류가 발생했습니다.');
      return [];
    }
  }

  /// [AUTH-FIX §4 · 판정280 C280-02] 아이디 찾기 응답 판독.
  ///   아이디 계정은 `{username, role}`. 카카오로 가입한 계정은 아이디가 없어 서버가 `providerAccounts`
  ///   (`[{provider:'kakao', role}]`)로 따로 준다 — `{username:'', role, provider:'kakao'}` 행으로 합쳐 돌려준다.
  ///   예전에는 providerAccounts 를 버려 정상 카카오 회원에게 '일치하는 계정 없음' 을 보였다.
  static List<Map<String, String>> parseFindUsernameResponse(Object? data) {
    if (data is! Map) return [];
    final out = <Map<String, String>>[];
    final raw = data['accounts'];
    if (raw is List) {
      out.addAll(raw.whereType<Map>().map((a) => {
            'username': (a['username'] as String?) ?? '',
            'role': (a['role'] as String?) ?? '',
          }).where((a) => a['username']!.isNotEmpty));
    }
    final prov = data['providerAccounts'];
    if (prov is List) {
      for (final p in prov.whereType<Map>()) {
        if (p['provider'] != 'kakao') continue;
        out.add({'username': '', 'role': (p['role'] as String?) ?? '', 'provider': 'kakao'});
      }
    }
    return out;
  }

  // [AUTH-FIX §2] 외국인 USER 비밀번호 찾기 1단계: username → OTP 발송
  // 반환: 마스킹된 전화번호 (e.g. "010-****-1234"), null = 실패
  Future<String?> sendOtpForPasswordReset(String username) async {
    final result = await AlfitApi.instance.auth.sendOtpForPasswordReset({'username': username.trim()});
    return result['maskedPhone'] as String?;
  }

  // [AUTH-FIX §2] 외국인 USER 비밀번호 찾기 2단계: OTP 검증 → Custom Token 발급
  // 반환: customToken, null = 실패
  // 예외를 삼키지 않음 — 호출자에서 FirebaseFunctionsException catch 필수
  Future<String?> resetPasswordWithOtp({
    required String username,
    required String code,
  }) async {
    final result = await AlfitApi.instance.auth
        .resetPasswordWithOtp({'username': username.trim(), 'code': code.trim()});
    return result['customToken'] as String?;
  }
}
