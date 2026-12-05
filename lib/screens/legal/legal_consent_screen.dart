// lib/screens/legal/legal_consent_screen.dart
//
// [R7-LEGAL.1B.1] 재동의가 필요할 때 가는 **하나의** 자리.
//
//   홈의 할 일도, 지원이 막혔을 때의 안내도 여기로 온다. 화면마다 다른
//   동의 다이얼로그를 만들면 같은 사건을 다른 말로 설명하게 된다.
//
//   묻는 방식은 가입·복구와 같다 — 본문을 보여 주고, 필수와 선택을 나누고,
//   사용자가 직접 고르고, 열람을 동의로 세지 않는다(`LegalConsentList`).
//   달라지는 것은 **왜 왔는가** 뿐이다.
//
//     RECONSENT_REQUIRED      "이용약관이 변경되었습니다"
//     LEGACY_CONSENT_UNKNOWN  "약관 동의 정보를 다시 확인해 주세요"
//
//   같은 화면을 쓰되 두 사건을 같은 문장으로 말하지 않는다. 하나는 우리가
//   약관을 바꿨다는 뜻이고, 하나는 예전 기록이 불완전하다는 뜻이다.

import 'package:flutter/material.dart';

import '../../models/core/legal_readiness.dart';
import '../../models/core/legal_terms_model.dart';
import '../../theme/app_colors.dart';
import '../../theme/light_app_bar_style.dart';
import '../../utils/format_helper.dart';
import '../../utils/responsive_helper.dart';
import '../../services/legal_terms_service.dart';
import '../../utils/terms_consent_plan.dart';
import '../../utils/text_layout.dart';
import '../../utils/toast_helper.dart';
import '../../widgets/auth/legal_consent_list.dart';
import 'legal_consent_reads.dart';

class LegalConsentScreen extends StatefulWidget {
  const LegalConsentScreen({super.key, this.reads});

  /// 테스트에서 갈아끼우는 경계. 운영에서는 null.
  final LegalConsentReads? reads;

  @override
  State<LegalConsentScreen> createState() => _LegalConsentScreenState();
}

class _LegalConsentScreenState extends State<LegalConsentScreen> {
  late final LegalConsentReads _reads = widget.reads ?? LegalConsentReads.of();

  LegalReadiness _readiness = LegalReadiness.loading;
  // [R7-PAYROLL-POLICY.5B] 서버가 판정한 시행 중 약관.
  EffectiveLegalTerms? _terms;
  Map<String, StoredConsent> _stored = const {};
  Map<String, bool> _choices = const {};
  final Set<String> _viewed = <String>{};
  bool _submitting = false;
  String? _errorMessage;
  /// [J14] 마지막 '저장된 동의 다시 읽기'가 실패했다(이전 선택 유지 · 확인 못 함).
  bool _storedRefreshFailed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _readiness = LegalReadiness.loading;
      _errorMessage = null;
    });
    try {
      final results = await Future.wait([
        _reads.readiness(),
        _reads.terms(),
        _reads.storedConsent(),
      ]);
      if (!mounted) return;
      final readiness = results[0] as LegalReadiness;
      final terms = results[1] as EffectiveLegalTerms;
      final stored = StoredConsent.parseMap(results[2]);
      // [R7-PAYROLL-POLICY.5B] 필수 항목이 없는 응답을 "동의할 것이 없다"
      //   로 읽지 않는다 — 부분 응답을 정상으로 위장하지 않는다.
      if (!terms.hasRequiredItems) {
        setState(() => _readiness = LegalReadiness.error);
        return;
      }
      setState(() {
        _readiness = readiness;
        _terms = terms;
        _stored = stored;
        _choices = TermsConsentPlan.initialChoices(
            activeItems: terms.activeItems, stored: stored);
      });
    } catch (e) {
      debugPrint('⚠️ 약관 상태 조회 실패: $e');
      if (!mounted) return;
      // 조회 실패를 "동의하지 않았다" 로 바꾸지 않는다.
      setState(() => _readiness = LegalReadiness.error);
    }
  }

  Future<void> _submit() async {
    final terms = _terms;
    if (terms == null) return;
    if (!TermsConsentPlan.allRequiredChosen(
        activeItems: terms.activeItems, stored: _stored, choices: _choices)) {
      setState(() => _errorMessage = '필수 약관에 동의해야 계속할 수 있습니다.');
      return;
    }

    setState(() {
      _submitting = true;
      _errorMessage = null;
    });
    // [.54] 기록 요청이 서버에서 **성공했는가**와 그 뒤 상태 재확인을 나눈다.
    //   예전에는 재확인 읽기 하나가 실패해도 "저장에 실패했습니다" 라고 말했다 —
    //   실제로는 저장된 동의를 실패로 말하고, 사용자는 같은 동의를 다시 보낸다.
    var recorded = false;
    try {
      final record = TermsConsentPlan.buildPayload(
        activeItems: terms.activeItems,
        stored: _stored,
        choices: _choices,
      );
      if (record.isNotEmpty) await _reads.recordConsent(record);
      recorded = true;
      if (!mounted) return;
      // 기록 뒤 canonical 상태를 **다시 묻는다** — 화면이 스스로
      // "이제 됐다" 고 판단하지 않는다.
      final fresh = await _reads.readiness();
      if (!mounted) return;
      setState(() {
        _readiness = fresh;
        _submitting = false;
      });
      if (!fresh.needsAttention) {
        ToastHelper.showSuccess('약관 동의가 완료되었습니다.');
        if (mounted) Navigator.of(context).pop(true);
      }
    } catch (e) {
      // [R7-PAYROLL-POLICY.5B] 고르는 사이에 약관이 시행되면 서버가 거절한다.
      //   그것을 평범한 저장 실패로 보여 주면 사용자는 같은 버튼을 계속
      //   누르고 계속 실패한다. 새 글을 다시 불러와 보여 주고, 고른 것을
      //   지우고, 사용자가 **다시** 고르게 한다 — 자동 승격하지 않는다.
      if (LegalTermsService.isTermsVersionStale(e)) {
        debugPrint('⚠️ 동의 제출 중 약관 시행본이 바뀌었다 — 재확인 요구');
        if (!mounted) return;
        setState(() => _submitting = false);
        await _load();
        if (!mounted) return;
        setState(() {
          _viewed.clear();
          _errorMessage = '약관이 변경되었습니다.\n변경된 내용을 확인하고 다시 동의해 주세요.';
        });
        return;
      }
      debugPrint('⚠️ 약관 동의 기록 실패: $e');
      if (!mounted) return;
      // [.54] 응답을 못 받은 경우 서버에는 저장됐을 수 있다. 저장된 기록을 다시 읽어
      //   이미 받은 항목은 잠그고, 다시 누를 때 같은 동의를 또 보내지 않게 한다.
      //   고른 값은 지우지 않는다. 읽기도 실패하면 그대로 둔다(자동 동의하지 않는다).
      await _refreshStored();
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _errorMessage = recorded
            ? '동의는 저장됐지만 상태를 확인하지 못했습니다.\n다시 시도해 주세요.'
            : _storedRefreshFailed
                ? '저장에 실패했을 수 있습니다.\n저장된 동의도 확인하지 못했어요. 연결을 확인하고 다시 시도해주세요.'
                : '저장에 실패했을 수 있습니다.\n연결을 확인하고 다시 시도해주세요.';
      });
    }
  }

  /// [.54] 저장된 동의만 다시 읽는다 — 서버에 이미 있는 항목을 화면에 반영한다.
  Future<void> _refreshStored() async {
    final terms = _terms;
    if (terms == null) return;
    _storedRefreshFailed = false;
    try {
      final stored = StoredConsent.parseMap(await _reads.storedConsent());
      if (!mounted) return;
      setState(() {
        _stored = stored;
        _choices = {
          ..._choices,
          for (final i in terms.activeItems)
            if (TermsConsentPlan.isSatisfied(i, stored)) i.id: true,
        };
      });
    } catch (e) {
      // [J14] 다시 읽기 실패 — 이전 선택은 그대로 두되(자동 동의 0) 저장 확인을 못 했다고 문구에 남긴다.
      debugPrint('⚠️ 저장된 동의 다시 읽기 실패: $e');
      _storedRefreshFailed = true;
    }
  }

  // ── 문구 — 사건이 다르면 다르게 말한다 ───────────────────────
  String get _headline => switch (_readiness.status) {
        LegalReadinessStatus.reconsentRequired => '이용약관이 변경되었습니다',
        LegalReadinessStatus.legacyConsentUnknown => '약관 동의 정보를 다시 확인해 주세요',
        _ => '약관 동의',
      };

  String get _body => switch (_readiness.status) {
        LegalReadinessStatus.reconsentRequired =>
          '변경된 내용을 확인하고 동의해 주세요.',
        LegalReadinessStatus.legacyConsentUnknown =>
          '이전 동의 기록으로는 어떤 내용에 동의하셨는지 확인할 수 없습니다.\n'
              '번거롭지만 현재 약관을 다시 확인해 주세요.',
        _ => '내용을 확인하고 선택해 주세요.',
      };

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.surface,
      appBar: AppBar(
        title: const Text('약관 동의'),
        backgroundColor: AppColors.surface,
        // [E2-APPBAR-ON-LIGHT] 흰 배경 — 테마의 흰 제목·아이콘을 이 화면만 덮는다.
        titleTextStyle: LightAppBarStyle.title(context),
        iconTheme: LightAppBarStyle.iconTheme,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
      ),
      body: SafeArea(child: _buildBody()),
    );
  }

  Widget _buildBody() {
    switch (_readiness.status) {
      case LegalReadinessStatus.loading:
        return const Center(child: CircularProgressIndicator());
      case LegalReadinessStatus.error:
        return _buildError();
      default:
        return _buildConsent();
    }
  }

  Widget _buildError() => Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.cloud_off_outlined,
                size: 40, color: AppColors.textTertiary),
            const SizedBox(height: 16),
            Text('약관 상태를 확인하지 못했어요',
                style: ResponsiveHelper.bodyStyle(context,
                    fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            // 모르는 것과 동의하지 않은 것은 다른 말이다.
            Text('동의하지 않았다는 뜻이 아닙니다.',
                textAlign: TextAlign.center,
                style: ResponsiveHelper.smallStyle(context,
                    color: AppColors.textTertiary)),
            const SizedBox(height: 16),
            OutlinedButton.icon(
              onPressed: _load,
              icon: const Icon(Icons.refresh, size: 18),
              label: const Text('다시 시도'),
            ),
          ],
        ),
      );

  /// [R7-PAYROLL-POLICY.5A] 시행 예정 약관 안내 한 줄.
  ///
  /// 발행과 시행은 다른 사건이다. 예정 약관은 **아직 효력이 없으므로**
  /// 여기서 동의를 받지 않는다 — 알려 주기만 한다. 동의를 받으면 그 글이
  /// 더 늦은 판으로 교체됐을 때 그 동의가 어느 글도 가리키지 않게 된다.
  String? get _upcomingNotice {
    final up = _readiness.upcoming;
    if (up.isEmpty) return null;
    // [.80] 시행일은 KST 자정 instant 다 — 기기 시간대 날짜로 그리면 GMT 기기에서 하루 앞(11/12 → 11/11)이 된다(Pixel5 확인).
    final dates = up
        .map((u) => u.effectiveAt)
        .whereType<DateTime>()
        .map(FormatHelper.toKstDate)
        .toList()
      ..sort();
    if (dates.isEmpty) {
      return '변경된 약관이 공지되어 있습니다. 시행일부터 적용됩니다.';
    }
    final d = dates.first;
    final sameDay = dates.every(
        (x) => x.year == d.year && x.month == d.month && x.day == d.day);
    final when = '${d.year}년 ${d.month}월 ${d.day}일';
    return sameDay
        ? '변경된 약관이 공지되어 있습니다. $when부터 적용됩니다.'
        : '변경된 약관이 공지되어 있습니다. 가장 이른 시행일은 $when입니다.';
  }

  Widget _buildUpcomingNotice(String notice) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppColors.infoBg,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.event_outlined,
                size: 16, color: AppColors.infoDark),
            const SizedBox(width: 8),
            // 좁은 화면에서 넘치지 않게 — 줄바꿈을 허용한다.
            Expanded(
              child: Text(notice,
                  style: ResponsiveHelper.smallStyle(context,
                      color: AppColors.infoDark)),
            ),
          ],
        ),
      );

  Widget _buildConsent() {
    final terms = _terms;
    if (terms == null) return const Center(child: CircularProgressIndicator());
    final items = terms.activeItems;
    final canProceed = TermsConsentPlan.allRequiredChosen(
        activeItems: items, stored: _stored, choices: _choices);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(24, 24, 24, 8),
            children: [
              // [.54] 큰 글자에서 '확|인해'·'동|의하셨는지'·'시도해주세|요' 로 끊겼다 — 낱말 단위(표시만).
              Text(TextLayout.keepWords(_headline), semanticsLabel: _headline,
                  style: Theme.of(context)
                      .textTheme
                      .titleLarge
                      ?.copyWith(fontWeight: FontWeight.bold)),
              const SizedBox(height: 12),
              Text(TextLayout.keepWords(_body), semanticsLabel: _body,
                  style: ResponsiveHelper.smallStyle(context)),
              if (_upcomingNotice case final notice?) ...[
                const SizedBox(height: 12),
                _buildUpcomingNotice(notice),
              ],
              const SizedBox(height: 20),
              LegalConsentList(
                items: items,
                stored: _stored,
                choices: _choices,
                viewed: _viewed,
                enabled: !_submitting,
                // 무엇이 달라졌는지 짚어 준다.
                // [.54] '(변경됨)' 은 새 판이 나온 항목에만 붙인다. 옛 기록이라 확인할 수 없는
                //   항목(legacyUnknown)은 약관이 바뀐 것이 아니다 — 머리글처럼 두 사건을 나눈다.
                highlightIds: _readiness.reconsentRequired.toSet(),
                onChanged: (id, v) =>
                    setState(() => _choices = {..._choices, id: v}),
                onViewed: (id) => setState(() => _viewed.add(id)),
              ),
              const SizedBox(height: 16),
              if (_errorMessage != null)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppColors.errorBg,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(TextLayout.keepWords(_errorMessage!),
                      semanticsLabel: _errorMessage,
                      style: ResponsiveHelper.smallStyle(context,
                          color: AppColors.error)),
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
          child: SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              onPressed: (_submitting || !canProceed) ? null : _submit,
              style: ElevatedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14)),
              child: _submitting
                  ? const SizedBox(
                      height: 20,
                      width: 20,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: AppColors.textOnDark))
                  : const Text('동의하고 계속하기'),
            ),
          ),
        ),
      ],
    );
  }
}
