part of 'document_management_screen.dart';

// R2-T2 분할 — 급여정보 수정 대화상자 · 세무 정보 시트 · 본문은 옮기기만 했다(원래 순서 그대로 · setState → _rebuild 통로, 같은 동작).

// ─────────────────────────────────────────────────────────────────────────────
// FC-DOC-02 OWNERSHIP FIX: _BankEditDialog
// customBankCtrl + accountNumberCtrl을 Dialog State가 직접 소유하고 dispose().
// ─────────────────────────────────────────────────────────────────────────────

class _BankEditResult {
  final String bankName;
  final String accountNumber;
  // [V3 FOREIGN HOLDER] 외국인만 사용 — 내국인은 null (CF가 users.name으로 자동 설정)
  final String? accountHolder;
  const _BankEditResult({
    required this.bankName,
    required this.accountNumber,
    this.accountHolder,
  });
}

class _BankEditDialog extends StatefulWidget {
  final String? initialBank;
  final String initialAccountNumber;
  // [V3 FOREIGN HOLDER] 외국인만 사용 — 내국인은 false
  final bool isForeign;
  final String? initialAccountHolder;

  const _BankEditDialog({
    this.initialBank,
    required this.initialAccountNumber,
    this.isForeign = false,
    this.initialAccountHolder,
  });

  @override
  State<_BankEditDialog> createState() => _BankEditDialogState();
}

class _BankEditDialogState extends State<_BankEditDialog> {
  late String? _localBank;
  final _customBankCtrl = TextEditingController();
  late final TextEditingController _accountNumberCtrl;
  // [V3 FOREIGN HOLDER] 외국인용 예금주명 컨트롤러
  late final TextEditingController _accountHolderCtrl;

  @override
  void initState() {
    super.initState();
    _localBank = widget.initialBank;
    _accountNumberCtrl = TextEditingController(text: widget.initialAccountNumber);
    _accountHolderCtrl = TextEditingController(text: widget.initialAccountHolder ?? '');
  }

  @override
  void dispose() {
    _customBankCtrl.dispose();
    _accountNumberCtrl.dispose();
    _accountHolderCtrl.dispose();
    super.dispose();
  }

  String get _effectiveBankName => _localBank == '기타 (직접 입력)'
      ? _customBankCtrl.text.trim()
      : (_localBank ?? '');

  bool get _isSaveEnabled {
    final baseOk = _effectiveBankName.isNotEmpty &&
        _accountNumberCtrl.text.trim().isNotEmpty;
    if (!widget.isForeign) return baseOk;
    // 외국인: 예금주명 필수
    return baseOk && _accountHolderCtrl.text.trim().isNotEmpty;
  }

  @override
  Widget build(BuildContext context) {
    return StyledDialog(
      title: '급여정보 입력',
      subtitle: '급여 수령에 사용할 계좌 정보를 입력하세요',
      icon: Icons.account_balance_wallet,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          AppSelectField<String>(
            value: _localBank,
            hintText: '은행 / 증권사를 선택하세요',
            sheetTitle: '금융기관 선택',
            searchHint: '은행명을 검색해주세요',
            labelOf: (b) => b,
            prefixIcon: Icons.account_balance,
            // Dialog 안에서 바텀시트를 열 때 루트 Navigator 사용 — Focus/Overlay 중첩 크래시 방지
            useRootNavigator: true,
            groups: const [
              AppSelectGroup(
                header: '주요 은행',
                items: ['KB국민은행', '신한은행', 'NH농협은행', '우리은행', '하나은행', 'IBK기업은행'],
              ),
              AppSelectGroup(
                header: '인터넷 은행',
                items: ['카카오뱅크', '토스뱅크', '케이뱅크'],
              ),
              AppSelectGroup(
                header: '기타 금융기관',
                items: [
                  'SC제일은행', '씨티은행', 'KDB산업은행', '수협은행',
                  '경남은행', '광주은행', '대구은행', '부산은행', '전북은행', '제주은행',
                  '새마을금고', '신협', '저축은행', '우체국',
                  '미래에셋증권', '삼성증권', 'NH투자증권', 'KB증권', '한국투자증권',
                  '키움증권', '신한투자증권', '대신증권', '메리츠증권', '하나증권',
                  '교보증권', '현대차증권', '유안타증권',
                  '기타 (직접 입력)',
                ],
              ),
            ],
            onChanged: (value) => setState(() {
              _localBank = value;
              if (value != '기타 (직접 입력)') _customBankCtrl.clear();
            }),
          ),
          // '기타' 선택 시 직접 입력 필드 표시
          if (_localBank == '기타 (직접 입력)') ...[
            SizedBox(height: ResponsiveHelper.spacing(context, 12)),
            CommonWidgets.textField(
              context: context,
              controller: _customBankCtrl,
              label: '금융기관명 직접 입력',
              hint: '예: OO저축은행, OO캐피탈',
              icon: Icons.edit_outlined,
              onChanged: (_) => setState(() {}),
            ),
          ],
          SizedBox(height: ResponsiveHelper.spacing(context, 16)),
          CommonWidgets.textField(
            context: context,
            controller: _accountNumberCtrl,
            label: '계좌번호',
            hint: '- 없이 숫자만 입력',
            icon: Icons.credit_card,
            keyboardType: TextInputType.number,
            onChanged: (_) => setState(() {}),
          ),
          // [V3 FOREIGN HOLDER] 외국인만 예금주명 입력 필드 표시
          // 내국인은 CF가 users.name으로 자동 설정
          if (widget.isForeign) ...[
            SizedBox(height: ResponsiveHelper.spacing(context, 16)),
            CommonWidgets.textField(
              context: context,
              controller: _accountHolderCtrl,
              label: '예금주명',
              hint: '통장에 표시된 예금주명을 입력해주세요',
              icon: Icons.person_outline,
              onChanged: (_) => setState(() {}),
            ),
          ],
        ],
      ),
      actions: [
        StyledDialogButton.cancel(
          onPressed: () => Navigator.pop(context),
        ),
        StyledDialogButton.primary(
          text: '저장',
          // 은행 선택 + 계좌번호 미입력 시 null → 자동 disabled (grey)
          // 외국인: 예금주명도 필수 (_isSaveEnabled에서 검증)
          onPressed: _isSaveEnabled
              ? () => Navigator.pop(
                    context,
                    _BankEditResult(
                      bankName: _effectiveBankName,
                      accountNumber: _accountNumberCtrl.text.trim(),
                      // 외국인만 accountHolder 전달 — 내국인은 null (CF가 name으로 자동)
                      accountHolder: widget.isForeign
                          ? _accountHolderCtrl.text.trim()
                          : null,
                    ),
                  )
              : null,
        ),
      ],
    );
  }
}

// ══════════════════════════════════════════════════════════════
// [PII-B4-R1.4] 세무정보 입력 시트
//
//   여기가 전체번호를 손에 쥐는 **유일한 순간**이다. 그래서 신분증
//   대조도 여기서 한다 — 등록이 끝나면 앱은 그 번호를 다시 알 수 없다.
//
//   제출 후에는 컨트롤러를 비우고 시트를 닫는다(§29).
// ══════════════════════════════════════════════════════════════
/// [FULL13-REEVAL.2] 위젯 시험용 주입 지점 — Storage·ML Kit·callable 대신 합성 함수를 넣는다.
///   운영 코드는 이 값을 설정하지 않는다(null 이면 실제 구현).
@visibleForTesting
class TaxIdentitySheetHooks {
  static Future<File?> Function(String storagePath)? download;
  static Future<Map<String, dynamic>> Function(
      String imagePath, String expectedName, String expected, bool isForeign)? ocr;
  static Future<String?> Function(String kind, String value,
      DocFieldOutcome match, TaxIdDocumentEvidence? evidence)? submit;
  static Future<ForeignIdOcrResult> Function(String imagePath)? foreignOcr;

  static void reset() {
    download = null;
    ocr = null;
    submit = null;
    foreignOcr = null;
  }
}

/// [FULL13-REEVAL.2] 위젯 시험에서 시트를 직접 띄운다.
@visibleForTesting
Widget debugTaxIdentitySheet({
  required UserModel user,
  bool isUpdate = false,
  bool isForeignRecovery = false,
}) =>
    _TaxIdentitySheet(
        user: user, isUpdate: isUpdate, isForeignRecovery: isForeignRecovery);

class _TaxIdentitySheet extends StatefulWidget {
  const _TaxIdentitySheet({
    required this.user,
    required this.isUpdate,
    this.isForeignRecovery = false,
  });

  final UserModel user;
  final bool isUpdate;

  /// [R1.4.1] 수집이 꺼져 있을 때 가입한 외국인의 1회 복구인가.
  ///   서버가 입력값을 가입 때 만든 신원 지문과 대조한다(번호 확인).
  ///   [FULL13-REEVAL.2] 그와 별개로, 올라간 등록증이 있으면 그 사진을 다시
  ///   읽어 문서 대조 근거를 보낸다(대조 버튼·안내 문구는 붙이지 않는다).
  ///   이름은 독립 근거가 없어 UNASSESSED 로 보낸다.
  final bool isForeignRecovery;

  @override
  State<_TaxIdentitySheet> createState() => _TaxIdentitySheetState();
}

class _TaxIdentitySheetState extends State<_TaxIdentitySheet> {
  final _frontCtrl = TextEditingController();
  final _backCtrl = TextEditingController();
  final _backFocus = FocusNode();

  /// [FULL13-REEVAL.3] 외국인 복구에서만 — 등록증 기재대로 직접 입력하는 영문 이름.
  ///   비교에만 쓰고 저장하지 않는다.
  final _legalNameCtrl = TextEditingController();

  bool _busy = false;
  String? _error;

  /// 신분증 대조 결과 — 하지 않았으면 UNASSESSED다.
  ///
  ///   이 값은 **등록 가부를 정하지 않는다**. 서버가 형식·본인인증 정보·
  ///   검증부호로 판단하고, 이건 "확인이 필요한가"를 말할 뿐이다(§20).
  DocFieldOutcome _match = DocFieldOutcome.unassessed;
  bool _checking = false;

  /// [FULL13-REEVAL] 현재 업로드 신분증을 다시 읽은 근거 — 서버가 판정한다.
  ///   입력이 바뀌면 버린다(그 값에 대한 근거가 아니다).
  TaxIdDocumentEvidence? _evidence;

  bool get _hasUploadedIdCard =>
      (widget.user.idCardImagePath?.isNotEmpty ?? false) &&
      (widget.user.idDocumentVersion ?? 0) > 0;

  /// 본인 Storage 경로의 현재 신분증을 임시 파일로 받는다(호출자가 삭제).
  ///   쓰기 도중 실패하면 반쯤 쓴 파일을 여기서 지운다.
  Future<File?> _downloadUploadedIdCard() async {
    final path = widget.user.idCardImagePath!;
    final hook = TaxIdentitySheetHooks.download;
    if (hook != null) return hook(path);
    final bytes =
        await FirebaseStorage.instance.ref(path).getData(10 * 1024 * 1024);
    if (bytes == null) return null;
    final dir = await getTemporaryDirectory();
    final file = File(
        '${dir.path}/tax_idcheck_${DateTime.now().millisecondsSinceEpoch}.jpg');
    try {
      await file.writeAsBytes(bytes, flush: true);
    } catch (_) {
      try {
        await file.delete();
      } catch (_) {/* 없으면 무시 */}
      rethrow;
    }
    return file;
  }

  Future<Map<String, dynamic>> _ocr(String imagePath) async {
    if (widget.isForeignRecovery) {
      // [FULL13-REEVAL.3] 외국인 복구: 가입 때와 같은 등록증 OCR 로 읽고,
      //   이번에 직접 입력한 영문 이름과 비교한다(저장된 legalName 은 OCR 로 채워졌을
      //   수 있어 기준으로 쓰지 않는다). 번호는 후보로만 — 판정은 서버가 한다.
      final fHook = TaxIdentitySheetHooks.foreignOcr;
      final r = fHook != null
          ? await fHook(imagePath)
          : await ForeignIdOcrService.recognizeFromPath(imagePath);
      final raw = (r.foreignIdRaw ?? '').replaceAll(RegExp(r'\D'), '');
      return {
        'identifierOutcome': raw.length == 13
            ? (raw == _entered ? DocFieldOutcome.matched : DocFieldOutcome.mismatch)
            : DocFieldOutcome.unreadable,
        'nameOutcome':
            ForeignIdOcrService.compareTypedLegalName(_legalNameCtrl.text, r),
        'identifierCandidates': raw.length == 13 ? <String>[raw] : const <String>[],
      };
    }
    final name = widget.user.name;
    final hook = TaxIdentitySheetHooks.ocr;
    if (hook != null) return hook(imagePath, name, _entered, false);
    return OcrVerificationHelper.verifyIdCardName(
      imagePath,
      name,
      expectedResidentNumber: _entered,
    );
  }

  @override
  void dispose() {
    _frontCtrl.dispose();
    _backCtrl.dispose();
    _backFocus.dispose();
    _legalNameCtrl.dispose();
    super.dispose();
  }

  String get _entered =>
      '${_frontCtrl.text.trim()}${_backCtrl.text.trim()}'
          .replaceAll(RegExp(r'\D'), '');

  bool get _canSubmit => _entered.length == 13 && !_busy;

  /// 신분증 사진과 대조. 선택 사항이며, 실패해도 등록을 막지 않는다.
  ///
  ///   [FULL13-REEVAL] 신분증이 이미 올라가 있으면 **그 사진**을 다시 읽는다 —
  ///   새로 찍은 사진은 서버의 현재 문서가 아니다. 그 근거([_evidence])를
  ///   등록과 함께 보내면 서버가 입력 13자리와 대조해 자동 대조를 다시 적는다.
  Future<void> _compareWithIdCard() async {
    if (_entered.length != 13) return;
    setState(() => _checking = true);
    File? image;
    try {
      final uploaded = _hasUploadedIdCard;
      image = uploaded
          ? await _downloadUploadedIdCard()
          : await ImageHelper.pickAndCompressImage(
              context,
              type: ImageType.document,
              useBottomSheet: true,
            );
      if (image == null || !mounted) return;
      final result = await _ocr(image.path).timeout(
          const Duration(seconds: 30),
          onTimeout: () => <String, dynamic>{});
      if (!mounted) return;
      // 시간 초과·인식 오류는 "못 읽었다"가 아니라 "판정 안 함"이다 — 근거를 보내지 않는다.
      final assessed = result.containsKey('identifierOutcome');
      setState(() {
        _match = result['identifierOutcome'] as DocFieldOutcome? ??
            DocFieldOutcome.unassessed;
        _evidence = (uploaded && assessed)
            ? TaxIdDocumentEvidence(
                idDocumentVersion: widget.user.idDocumentVersion!,
                name: result['nameOutcome'] as DocFieldOutcome? ??
                    DocFieldOutcome.unassessed,
                identifierCandidates:
                    (result['identifierCandidates'] as List<String>?) ??
                        const <String>[],
              )
            : null;
      });
    } catch (e) {
      // 대조 실패는 불일치가 아니다 — 모르는 상태로 둔다(§16·§37).
      //   [FULL13-REEVAL.2] 다운로드·OCR 실패면 근거도 보내지 않는다.
      if (mounted) {
        setState(() {
          _match = DocFieldOutcome.unassessed;
          _evidence = null;
        });
      }
    } finally {
      // 대조용 임시 파일은 업로드하지 않는다 — 여기서 끝난다.
      try {
        await image?.delete();
      } catch (_) {/* 이미 지워졌으면 무시 */}
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _submit() async {
    if (!_canSubmit) return;
    FocusScope.of(context).unfocus();
    // [FULL13-REEVAL] 올라간 신분증이 있는데 아직 대조하지 않았으면 먼저 한다 —
    //   정상 신청자가 버튼을 몰라서 수동 확인으로 떨어지지 않게. 실패해도 등록은 계속한다.
    //   [FULL13-REEVAL.2] 외국인 복구도 같다 — 지금 등록증 사진을 다시 읽는다.
    if (_hasUploadedIdCard && _evidence == null) {
      await _compareWithIdCard();
      if (!mounted) return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final value = _entered;
    final evidence = _evidence;
    final kind = widget.isForeignRecovery
        ? 'recoverForeign'
        : (widget.isUpdate ? 'update' : 'register');
    final hook = TaxIdentitySheetHooks.submit;
    final err = hook != null
        ? await hook(kind, value, _match, evidence)
        : widget.isForeignRecovery
            ? await TaxIdentityService.recoverForeign(value,
                documentEvidence: evidence)
            : widget.isUpdate
                ? await TaxIdentityService.update(value,
                    documentMatch: _match, documentEvidence: evidence)
                : await TaxIdentityService.register(value,
                    documentMatch: _match, documentEvidence: evidence);
    if (!mounted) return;
    if (err != null) {
      setState(() {
        _busy = false;
        _error = err;
      });
      return;
    }
    // [§29] 제출 즉시 입력값을 지운다 — 뒤로 가도 남아 있지 않게.
    _frontCtrl.clear();
    _backCtrl.clear();
    _evidence = null;
    if (!mounted) return;
    Navigator.pop(context, true);
  }

  ({String text, Color color})? get _matchHint => switch (_match) {
        DocFieldOutcome.matched =>
          (text: '신분증의 번호와 같습니다', color: AppColors.successDark),
        // [DU281 TX3] errorFaded(#EF5350 3.49) → errorDark, grey600 → 보조색
        DocFieldOutcome.mismatch => (
            text: '신분증의 번호와 다릅니다. 입력값을 확인해주세요',
            color: AppColors.errorDark
          ),
        DocFieldOutcome.unreadable => (
            text: '신분증에서 번호를 읽지 못했습니다. 등록은 계속할 수 있어요',
            color: AppColors.textSecondary
          ),
        DocFieldOutcome.unassessed => null,
      };

  @override
  Widget build(BuildContext context) {
    final hint = _matchHint;
    // [DU281 TX7] 320·2.0 에서 내용이 아래로 305px(키보드가 뜨면 585px) 넘쳐 입력칸·'등록하기'에 닿지 못했다 —
    //   내용을 스크롤 안에 둔다(키보드 높이만큼 아래 여백은 그대로).
    return SingleChildScrollView(
      child: Padding(
      padding: EdgeInsets.only(
        left: ResponsiveHelper.spacing(context, 20),
        right: ResponsiveHelper.spacing(context, 20),
        top: ResponsiveHelper.spacing(context, 20),
        bottom: MediaQuery.of(context).viewInsets.bottom +
            ResponsiveHelper.spacing(context, 20),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // [DU281 TX1] 기본 grey700 15 → 시트 제목(subtitle bold 본문색, O057 과 같다). 낱말 단위.
          Text(TextLayout.keepWords(widget.isUpdate ? '세무정보 수정' : '세무정보 등록'),
              semanticsLabel: widget.isUpdate ? '세무정보 수정' : '세무정보 등록',
              style: ResponsiveHelper.subtitleStyle(context)
                  .copyWith(fontWeight: FontWeight.bold, color: AppColors.textPrimary)),
          SizedBox(height: ResponsiveHelper.spacing(context, 6)),
          // [DU281 r1] 낱말 단위(B320 '쓰이/는'·'다/시')
          Text(
            TextLayout.keepWords(widget.isForeignRecovery
                ? '가입할 때 확인한 외국인등록번호를 한 번 더 입력해주세요.\n'
                    '가입 정보와 같은 번호일 때만 등록됩니다.'
                : '소득신고·원천징수에 쓰이는 주민등록번호입니다.\n'
                    '등록한 번호는 화면에 다시 표시되지 않습니다.'),
            // [DU281 TX2] grey600(4.61) → 보조색
            style:
                ResponsiveHelper.smallStyle(context, color: AppColors.textSecondary),
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 12)),
          // [RELEASE-CORRECTION-PRIVACY-INLINE-DISCLOSURE]
          //   번호를 입력받기 **전에** 민감정보라는 점과, 사업장 관리자가
          //   어떤 조건에서 열 수 있는지를 말한다. 동의 게이트가 아니라 고지다.
          const PrivacyInlineNotice(
            disclosure: PrivacyDisclosure.taxIdentity,
            icon: Icons.lock_outline,
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 16)),
          // [DU282 DF1] 큰 글자: 두 칸을 나란히 두면 '앞 6자리' 값이 칸보다 넓어 앞이 잘려 보였다
          //   (320·2.0 칸 89.1 < 글자 109.6, '00101'). 위아래로 둔다 — 입력 순서·포커스 이동·가림은 같다.
          //   기본 배율은 기존 가로 배치 그대로(DU274·DU276 과 같은 큰 글자 전환 기준).
          if (MediaQuery.textScalerOf(context).scale(10) >= 13)
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _digitField(_frontCtrl, 6, '앞 6자리',
                    autofocus: true,
                    onFilled: () => _backFocus.requestFocus()),
                SizedBox(height: ResponsiveHelper.spacing(context, 12)),
                _digitField(_backCtrl, 7, '뒤 7자리',
                    focusNode: _backFocus, obscure: true),
              ],
            )
          else
          Row(
            children: [
              Expanded(
                flex: 6,
                child: _digitField(_frontCtrl, 6, '앞 6자리',
                    autofocus: true,
                    onFilled: () => _backFocus.requestFocus()),
              ),
              Padding(
                padding: EdgeInsets.symmetric(
                    horizontal: ResponsiveHelper.spacing(context, 8)),
                child: const Text('-'),
              ),
              Expanded(
                flex: 7,
                child: _digitField(_backCtrl, 7, '뒤 7자리',
                    focusNode: _backFocus, obscure: true),
              ),
            ],
          ),
          // [FULL13-REEVAL.3] 외국인 복구 — 영문 이름을 등록증 기재대로 한 번 입력한다.
          //   지금 올라간 등록증의 이름과 비교하는 데만 쓰고 저장하지 않는다.
          if (widget.isForeignRecovery) ...[
            SizedBox(height: ResponsiveHelper.spacing(context, 12)),
            TextField(
              controller: _legalNameCtrl,
              textCapitalization: TextCapitalization.characters,
              decoration: const InputDecoration(
                labelText: '영문 이름 (등록증 기재대로)',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              onChanged: (_) => setState(() => _evidence = null),
            ),
          ],
          if (hint != null) ...[
            SizedBox(height: ResponsiveHelper.spacing(context, 10)),
            // [DU281 r2] 낱말 단위(B320 '다릅니/다'). 읽기 이름은 원문.
            Text(TextLayout.keepWords(hint.text),
                semanticsLabel: hint.text,
                style: ResponsiveHelper.smallStyle(context, color: hint.color)), // [DU281 TX3] tiny → small
          ],
          if (_error != null) ...[
            SizedBox(height: ResponsiveHelper.spacing(context, 10)),
            Text(TextLayout.keepWords(_error!),
                semanticsLabel: _error,
                // [DU281 TX4] tiny errorFaded(3.49) → small errorDark · [r2] 낱말 단위
                style: ResponsiveHelper.smallStyle(context,
                    color: AppColors.errorDark)),
          ],
          SizedBox(height: ResponsiveHelper.spacing(context, 14)),
          // 대조는 선택이다. 건너뛰어도 등록은 된다 — 확인은 나중에
          // 관리자가 신분증 원본과 직접 한다(§37).
          //
          // [R1.4.1] 외국인 복구에는 붙이지 않는다. 서버가 가입 때 만든
          //   신원 지문과 직접 대조하므로 OCR보다 확실하다.
          if (!widget.isForeignRecovery) TextButton.icon(
            onPressed: (_entered.length == 13 && !_checking && !_busy)
                ? _compareWithIdCard
                : null,
            icon: _checking
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.badge_outlined, size: 16),
            label: Text(_checking ? '확인 중…' : '신분증 사진으로 확인 (선택)'),
            // [DU281 TX5] padding 0(터치 48 미만)·글자색 직접 지정(누를 수 없을 때도 같은 색) →
            //   대표색 글자 버튼 48, 스타일은 textStyle 로(비활성은 테마 비활성색)
            style: TextButton.styleFrom(
              foregroundColor: AppColors.brand,
              minimumSize: const Size(48, 48),
              padding: EdgeInsets.symmetric(horizontal: ResponsiveHelper.spacing(context, 4)),
              textStyle: ResponsiveHelper.smallStyle(context, fontWeight: FontWeight.w600),
            ),
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 14)),
          SafeArea(
            top: false,
            child: SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: _canSubmit ? _submit : null,
                // [DU281 TX6] 대표색 52, 비활성 grey200 위 보조색(DU280 과 같다)
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.brand,
                  foregroundColor: AppColors.textOnDark,
                  disabledBackgroundColor: AppColors.grey200,
                  disabledForegroundColor: AppColors.textSecondary,
                  elevation: 0,
                  minimumSize: const Size.fromHeight(52),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                child: _busy
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: AppColors.textOnDark))
                    : Text(widget.isUpdate ? '수정하기' : '등록하기'),
              ),
            ),
          ),
        ],
      ),
      ),
    );
  }

  Widget _digitField(
    TextEditingController ctrl,
    int len,
    String label, {
    bool autofocus = false,
    bool obscure = false,
    FocusNode? focusNode,
    VoidCallback? onFilled,
  }) =>
      TextField(
        controller: ctrl,
        focusNode: focusNode,
        autofocus: autofocus,
        obscureText: obscure,
        keyboardType: TextInputType.number,
        maxLength: len,
        // [§29] 복사·붙여넣기 메뉴를 열지 않는다.
        enableInteractiveSelection: false,
        decoration: InputDecoration(
          labelText: label,
          counterText: '',
          border: const OutlineInputBorder(),
          isDense: true,
        ),
        onChanged: (v) {
          // 입력이 바뀌면 이전 대조 결과는 더 이상 이 값에 대한 것이 아니다.
          setState(() {
            _match = DocFieldOutcome.unassessed;
            _evidence = null;
          });
          if (v.length == len) onFilled?.call();
        },
      );
}
