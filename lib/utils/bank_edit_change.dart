// [12-06 감사5 D5-03] 급여 계좌 대화상자 결과가 지금 등록된 값과 같은가.
//   서버(callableUpdateBankAccount)는 호출마다 계좌가 바뀐 것으로 보고 통장사본·검토 기록을 지운다
//   (클라이언트 암호문 IV 가 매번 달라 서버가 같은 계좌인지 판별할 수 없다). 같으면 부르지 않는다.
//   계좌번호는 숫자만 비교(하이픈·공백 무시) · 예금주는 외국인만 사용자가 입력하므로 값이 온 경우에만 비교한다.
import '../models/core/user_model.dart';

String _digits(String? s) => (s ?? '').replaceAll(RegExp(r'[^0-9]'), '');

bool bankEditUnchanged(UserModel? user, String bankName, String accountNumber, String? accountHolder) {
  if (user == null) return false;
  final curNumber = _digits(user.accountNumber);
  if (curNumber.isEmpty || (user.bankName ?? '').isEmpty) return false;
  if (user.bankName != bankName || curNumber != _digits(accountNumber)) return false;
  final holder = accountHolder?.trim() ?? '';
  if (holder.isNotEmpty && holder != (user.accountHolder ?? '').trim()) return false;
  return true;
}
