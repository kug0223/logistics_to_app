import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../models/core/application_model.dart';
import '../../models/core/business_model.dart';
import '../../models/core/business_work_type_model.dart';
import '../../models/core/employment_contract_model.dart';
import '../../models/core/to_model.dart';
import '../../models/core/work_detail_data.dart';
import '../../models/core/insurance_rate_model.dart';
import '../../services/firestore_service.dart';
import '../../services/work_type_guide_resolver.dart';
import '../../utils/responsive_helper.dart';
import '../../utils/format_helper.dart';
import '../../utils/expected_daily_wage.dart';
import '../../utils/dialog_helper.dart';
import '../../utils/image_helper.dart';
import '../../utils/toast_helper.dart';
import '../../utils/text_layout.dart';
import '../../theme/app_colors.dart';
import 'schedule_detail_reads.dart';
import 'styled_dialog.dart';
import '../../widgets/common/loading_widget.dart';
import '../../widgets/common/tax_deduction_badge.dart';
import '../../widgets/work_type_icon.dart';
import '../../presentation/presentation.dart';

/// 내 스케줄 → 근무 상세 BottomSheet
///
/// "공고 상세"가 아니라 "내가 실제로 근무할 일정"을 확인하는 화면.
/// ApplicationModel이 최우선 소스 — 지원/확정 당시 서버 스냅샷 데이터.
///
/// 데이터 우선순위:
///   wage/wageType     → CF가 Slot/TO에서 추출한 서버 스냅샷 (CASE A)
///   startTime/endTime → 클라이언트 제공, HH:MM 검증 (CASE C, 정상 흐름에서 Slot과 일치)
///   정산/공제/입금    → WorkDetailData (TOModel 배열 내 매칭)
///   주소/편의시설     → BusinessModel
///   업무 안내        → BusinessWorkTypeModel
class ScheduleDetailDialog extends StatefulWidget {
  final ApplicationModel application;

  /// 테스트 주입용. 생략하면 기존 FirestoreService 조회.
  final ScheduleDetailReads? reads;

  /// 여는 쪽이 **이미 가진** 본인 계약(추가 조회 0). 이 지원서에 정확히 연결된 것만 쓴다
  ///   (applicationId · applicationIds · 근로자 uid 일치). 공고를 못 읽을 때 정산 주기·입금 예정의 출처.
  final EmploymentContractModel? contract;

  /// 여는 쪽(일정 카드)이 이미 가진 근태로 판정한 예상 단계 여부.
  ///   true 일 때만 급여 행을 하루 예상 계약(약속 시각·휴게 · null 휴게 = 확인 필요)으로 보인다. 기본 false = 기존 행.
  final bool showExpectedWage;

  const ScheduleDetailDialog({
    super.key,
    required this.application,
    this.reads,
    this.showExpectedWage = false,
    this.contract,
  });

  @override
  State<ScheduleDetailDialog> createState() => _ScheduleDetailDialogState();
}

class _ScheduleDetailDialogState extends State<ScheduleDetailDialog> {
  late final ScheduleDetailReads _reads =
      widget.reads ?? ScheduleDetailReads.of(FirestoreService());
  bool _isLoading = true;
  BusinessModel? _business;
  BusinessWorkTypeModel? _workType;
  WorkDetailData? _workDetail;
  String _netTime = '';
  /// 공고 읽기 결과 — ok 가 아니면 본인 약속(지원서·연결 계약)으로 보이고 그 사실을 한 줄로 말한다.
  ScheduleToAccess _toAccess = ScheduleToAccess.ok;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (mounted && !_isLoading) setState(() => _isLoading = true);
    try {
      // 세 읽기를 서로 묶지 않는다 — 사업장·업무 안내 읽기 실패가 본인 약속값 표시를 막지 않게.
      //   공고는 없음·비공개·실패를 가려 받는다(실패만 다시 시도).
      final results = await Future.wait<Object?>([
        _reads.businessById(widget.application.businessId).then<BusinessModel?>((b) => b, onError: (Object e) { // err-ok: J14 선택 정보(사업장 문서)만 없음 — 본인 약속값(시간·급여)은 지원서에서 그대로 표시 · 세 읽기 분리(판정 A)
          debugPrint('⚠️ 일정 상세 사업장 읽기 실패: ${e.runtimeType}');
          return null;
        }),
        _reads.readTo(widget.application),
        _reads.workTypeCatalog(widget.application.businessId).then<WorkTypeCatalog>((c) => c, onError: (Object e) { // err-ok: J14 선택 정보(업무 안내 catalog)만 없음 — 업무 이름·시간은 지원서 스냅샷으로 표시(판정 A)
          debugPrint('⚠️ 일정 상세 업무 안내 읽기 실패: ${e.runtimeType}');
          return WorkTypeCatalog.empty;
        }),
      ]);
      final biz = results[0] as BusinessModel?;
      final toRead = results[1] as ScheduleToRead;
      final to  = toRead.to;
      final catalog = results[2] as WorkTypeCatalog;

      final wd = _resolveWorkDetail(to);
      // 업무 안내는 이 근무가 고른 업무유형 문서의
      //   최신본이다(공고 근무의 workTypeId). 이름으로 찾지 않고, 못 고르면 다른 업무로 대체하지
      //   않는다(예전 `wts.first` 폴백은 다른 업무의 사진·주의사항을 이 근무의 것처럼 보였다).
      //   업무명·임금·시간은 지원서 저장본이라 영향이 없다.
      final wt = WorkTypeGuideResolver.resolve(
        workTypeId: wd?.workTypeId,
        workTypeName: widget.application.selectedWorkType,
        catalog: catalog,
        businessId: to?.businessId ?? widget.application.businessId,
        postedAt: to?.storedCreatedAt,
      );
      final app = widget.application;
      // [F295-TIME-01] 예상 단계(showExpectedWage)에서는 시간 보조도 급여 행과 같은 기준 — 이 지원서의 시작·끝 +
      //   약속 휴게(nullable · 공고 현재 휴게로 보충하지 않는다)를 helper netMinutesOf 로. 휴게 모름/무효 · 종료=시작이면
      //   순시간을 숨긴다(시작~끝 시각은 그대로). 산정·확정 단계는 기존 계산 그대로.
      final String nt;
      if (widget.showExpectedWage) {
        final net = ExpectedDailyWage.netMinutesOf(app.startTime, app.endTime, app.breakMinutes);
        nt = net == null ? '' : FormatHelper.formatCompactHours(net);
      } else {
        // 휴게는 공고 업무 → 없으면 지원서 약속 휴게. 둘 다 모르면(레거시 null) 0분으로 바꾸지 않고 숨긴다.
        final brk = wd?.breakMinutes ?? app.breakMinutes;
        nt = brk == null
            ? ''
            : FormatHelper.calcNetWorkTime(app.startTime, app.endTime, breakMinutes: brk);
      }

      if (!mounted) return;
      setState(() {
        _business = biz;
        _workType = wt;
        _workDetail = wd;
        _netTime = nt;
        _toAccess = toRead.access;
        _isLoading = false;
      });
    } catch (e) {
      debugPrint('❌ 상세 정보 로드 실패: $e');
      if (!mounted) return;
      setState(() => _isLoading = false);
      ToastHelper.showError('일정 정보를 불러오는데 실패했습니다.');
    }
  }

  Widget _wageRow(BuildContext context, ApplicationModel app) {
    final e = widget.showExpectedWage
        ? ExpectedDailyWage.forPromise(
            wageType: app.wageType,
            rate: app.wage,
            startTime: app.startTime,
            endTime: app.endTime,
            breakMinutes: app.breakMinutes)
        : null;
    final line = e == null ? null : ExpectedWageText.combined(e);
    if (line == null) {
      final label = app.wageTypeLabel;
      final amount = ExpectedWageText.rawWage(app.wage);
      return Text(label.isNotEmpty ? '$amount / $label' : amount, style: _valueStyle(context));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(TextLayout.keepWords(line), semanticsLabel: line, style: _valueStyle(context)),
        if (e!.isEstimate) ...[
          SizedBox(height: ResponsiveHelper.spacing(context, 4)),
          Text(
            ExpectedWageText.disclosure,
            style: ResponsiveHelper.smallStyle(context, color: AppColors.textSecondary),
          ),
        ],
      ],
    );
  }

  // WorkDetail 매칭: workType + startTime 우선, 레거시 폴백, 최종 ApplicationModel 복원
  WorkDetailData? _resolveWorkDetail(TOModel? to) {
    if (to == null) return null;
    final app = widget.application;

    final exact = to.workDetails
        .where((d) => d.workType == app.selectedWorkType && d.startTime == app.startTime)
        .firstOrNull;
    if (exact != null) return exact;

    final sameType = to.workDetails
        .where((d) => d.workType == app.selectedWorkType)
        .toList();
    if (sameType.length == 1) return sameType.first;

    // 매칭 실패 — 예전에는 지원서 값으로 WorkDetailData 를 **기본값과 함께** 만들어(정산·공제 기본값)
    //   확정 약속처럼 보였다. 이제 null 로 두고, 본인 약속(지원서·연결 계약)과 '확인 필요' 로 말한다.
    return null;
  }

  /// 이 지원서에 **정확히** 연결된 본인 계약인가(지원서 id · 근로자 uid).
  EmploymentContractModel? get _linkedContract {
    final c = widget.contract;
    final app = widget.application;
    if (c == null) return null;
    final linked = c.applicationId == app.id || c.applicationIds.contains(app.id);
    return (linked && c.workerId == app.uid) ? c : null;
  }

  /// 정산 주기·입금 예정의 출처 — 공고 업무 → 연결 계약 스냅샷(값이 **저장돼 있을 때만** ·
  ///   ContractSnapshot.fromMap 의 기본값을 쓰지 않도록 nullable 필드만 본다) → 모름(null).
  WorkDetailData? get _paySource {
    final wd = _workDetail;
    if (wd != null) return wd;
    final snap = _linkedContract?.snapshot;
    final type = snap?.payScheduleType;
    if (snap == null || type == null || type.isEmpty) return null;
    final app = widget.application;
    return WorkDetailData(
      workType: app.selectedWorkType,
      wage: app.wage,
      wageType: app.wageType ?? 'daily',
      requiredCount: 0,
      startTime: app.startTime,
      endTime: app.endTime,
      payScheduleType: type,
      payScheduleDay: snap.payScheduleDay,
      payScheduleTime: snap.payScheduleTime,
    );
  }

  /// 공고를 못 읽었을 때 한 줄 — 실패는 다시 시도 · 없음/비공개는 본인 약속으로 보인다는 사실.
  Widget _toAccessNotice(BuildContext context) {
    final String text = switch (_toAccess) {
      ScheduleToAccess.failed => '공고 정보를 불러오지 못했어요 · 아래는 내 지원에 저장된 약속이에요',
      ScheduleToAccess.denied => '공고 정보를 볼 수 없어요(비공개 등) · 아래는 내 지원에 저장된 약속이에요',
      ScheduleToAccess.missing => '삭제된 공고예요 · 아래는 내 지원에 저장된 약속이에요',
      ScheduleToAccess.ok => '',
    };
    return Padding(
      padding: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 12)),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: ResponsiveHelper.spacing(context, 8),
        children: [
          Text(TextLayout.keepWords(text),
              semanticsLabel: text,
              style: ResponsiveHelper.smallStyle(context, color: AppColors.textSecondary)),
          if (_toAccess == ScheduleToAccess.failed)
            TextButton(onPressed: _load, child: const Text('다시 시도')),
        ],
      ),
    );
  }

  // ─── 상태 배지 ────────────────────────────────────────────
  ({String label, Color bg, Color fg}) get _statusInfo {
    final status = widget.application.status;
    if (status == AppStatus.contractPending) {
      // [DU576] 일반정보 상태 계약 진행 중 = brandSurface/brand(판정139 §3 PP-STATUS-PAIR · 일정 카드와 같은 짝) — 표(근로자)와 같은 값.
      final p = StatusPresentations.ofApplication(status, audience: StatusAudience.worker);
      return (label: p.label, bg: p.bg, fg: p.fg);
    }
    if (AppStatus.confirmedStatuses.contains(status)) {
      return (label: '확정', bg: AppColors.successBg, fg: AppColors.successDark);
    }
    if (status == AppStatus.pending) {
      final p = StatusPresentations.ofApplication(status);
      return (label: p.short, bg: p.bg, fg: p.fg);
    }
    if (status == AppStatus.rejected) {
      // [J32·J34] 거절은 지난 사건 — 위험색 대신 근로자 표('지원 종료' · neutral 짝).
      final p = StatusPresentations.ofApplication(status, audience: StatusAudience.worker);
      return (label: p.label, bg: p.bg, fg: p.fg);
    }
    return (label: '취소', bg: AppColors.grey100, fg: AppColors.grey500);
  }

  // ─── 편의 계산 ─────────────────────────────────────────────
  bool get _hasTransportInfo =>
      _business != null &&
      (_business!.transportDescription?.isNotEmpty == true ||
          _business!.transportImageUrls?.isNotEmpty == true);

  bool get _hasWorkGuide {
    final wt = _workType;
    final biz = _business;
    return (wt != null &&
            (wt.description != null ||
                wt.thumbnailUrl != null ||
                wt.images?.isNotEmpty == true ||
                wt.duties != null ||
                wt.workEnvironment != null ||
                wt.requirements != null ||
                wt.precautions != null)) ||
        (biz?.precautions?.isNotEmpty == true);
  }

  String get _confirmMessage =>
      widget.application.confirmMessage?.trim() ?? '';

  String _attendanceLabel(String type) => switch (type) {
        'gps'    => 'GPS 위치 인증',
        'beacon' => '비콘 출근 인증',
        'both'   => 'GPS + 비콘 인증',
        _        => '',
      };

  // ═══════════════════════════════════════════════════════════
  // Build
  // ═══════════════════════════════════════════════════════════
  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * AppDialogSize.maxHeightRatio,
      ),
      decoration: const BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 위 막대(손잡이 + 닫기)만 고정한다. 머리글(배지·사업장명·업무명)은 본문과 함께 스크롤한다.
          //   v1 은 머리글을 고정한 채 키웠다. 그래서 B320(2배)에서 머리글이 시트 높이의 약 60% 를 차지하고
          //   본문 스크롤이 220px 만 남았다. 시안 일자리 상세도 위 막대만 고정이고 제목은 본문과 함께 움직인다.
          _buildTopBar(context),
          Flexible(
            child: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(
                ResponsiveHelper.spacing(context, 20),
                0,
                ResponsiveHelper.spacing(context, 20),
                ResponsiveHelper.spacing(context, 32),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildHeader(context),
                  if (_isLoading)
                    const Padding(
                      padding: EdgeInsets.all(40),
                      child: LoadingWidget(),
                    )
                  else ...[
                    SizedBox(height: ResponsiveHelper.spacing(context, 24)),
                    if (_toAccess != ScheduleToAccess.ok) _toAccessNotice(context),
                    _buildWorkInfoSection(context),
                    _Divider(),
                    _buildLocationSection(context),
                    if (_hasWorkGuide) ...[
                      _Divider(),
                      _buildWorkGuideSection(context),
                    ],
                    if (_confirmMessage.isNotEmpty) ...[
                      _Divider(),
                      _buildManagerNoteSection(context),
                    ],
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ─── 위 막대(고정) ───────────────────────────────────────
  /// 손잡이 + 닫기만 고정한다. 머리글은 본문과 함께 스크롤한다.
  Widget _buildTopBar(BuildContext context) {
    return SizedBox(
      height: 48,
      child: Stack(
        children: [
          Align(
            alignment: Alignment.topCenter,
            child: Container(
              margin: EdgeInsets.only(top: ResponsiveHelper.spacing(context, 12)),
              width: ResponsiveHelper.spacing(context, 40),
              height: 4,
              decoration: BoxDecoration(
                color: AppColors.grey300,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          Positioned(
            top: 0,
            right: ResponsiveHelper.spacing(context, 4),
            child: IconButton(
              onPressed: () => Navigator.pop(context),
              icon: const Icon(Icons.close),
              color: AppColors.textSecondary, // [DU256] grey400(1.9) → 읽히는 중립 아이콘
            ),
          ),
        ],
      ),
    );
  }

  // ─── 헤더 ────────────────────────────────────────────────
  Widget _buildHeader(BuildContext context) {
    final app = widget.application;
    final si = _statusInfo;
    final isLong = app.isLongTermApplication;

    // 머리글은 본문과 함께 스크롤한다(닫기는 고정 위 막대 _buildTopBar 로 옮겼다).
    //   좌우 여백은 스크롤 패딩(20)이 준다. 아래 선은 그대로 둔다.
    return Container(
      width: double.infinity,
      padding: EdgeInsets.only(
        top: ResponsiveHelper.spacing(context, 4),
        bottom: ResponsiveHelper.spacing(context, 14),
      ),
      // [DU256] 하드코딩 #E8E9ED → 공용 grey200
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: AppColors.grey200)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 날짜 배지 + 상태 배지
          Row(
            children: [
              // 날짜 배지
              Container(
                padding: EdgeInsets.symmetric(
                  horizontal: ResponsiveHelper.spacing(context, 8),
                  vertical: ResponsiveHelper.spacing(context, 3),
                ),
                decoration: BoxDecoration(
                  color: isLong ? AppColors.longTermBg : AppColors.shortTermBg,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  isLong
                      ? (app.workDaysDisplay ?? '장기')
                      : FormatHelper.formatDateCompact(app.workDate),
                  style: ResponsiveHelper.tinyStyle(context,
                      color: isLong
                          ? AppColors.longTermDark
                          : AppColors.shortTermDark,
                      fontWeight: FontWeight.bold),
                ),
              ),
              SizedBox(width: ResponsiveHelper.spacing(context, 6)),
              // 상태 배지
              Container(
                padding: EdgeInsets.symmetric(
                  horizontal: ResponsiveHelper.spacing(context, 8),
                  vertical: ResponsiveHelper.spacing(context, 3),
                ),
                decoration: BoxDecoration(
                  color: si.bg,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  si.label,
                  style: ResponsiveHelper.tinyStyle(context,
                      color: si.fg, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 8)),
          // 사업장명
          // [DU256] 시트에서 가장 큰 글자(시안 일자리 상세의 사업장명 위계). 말줄임 없이 이름 단위로 줄을 바꾼다
          //   — 식별 정보라 잘리면 어느 근무인지 모른다(보통 폭에서도 긴 이름이 잘렸다).
          Text(
            TextLayout.identity(app.businessName),
            semanticsLabel: app.businessName,
            style: ResponsiveHelper.titleStyle(context,
                color: AppColors.textPrimary, fontWeight: FontWeight.bold),
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 2)),
          // 업무명
          Row(
            children: [
              if (app.workTypeIcon != null)
                WorkTypeIcon.buildWithBackground(
                  iconString: app.workTypeIcon!,
                  iconColor: app.workTypeColor ?? '#2196F3',
                  backgroundColor: app.workTypeBackgroundColor ?? '#E3F2FD',
                  size: 10,
                  containerSize: 18,
                )
              else
                Icon(Icons.work_outline,
                    size: ResponsiveHelper.iconSize(context, 14),
                    color: AppColors.grey500),
              SizedBox(width: ResponsiveHelper.spacing(context, 6)),
              Flexible(
                // [DU256] 업무명 — 보조 글자색, 말줄임 없이 낱말 단위 줄바꿈.
                child: Text(
                  TextLayout.keepWords(app.selectedWorkType),
                  semanticsLabel: app.selectedWorkType,
                  style: ResponsiveHelper.bodyStyle(context, color: AppColors.textSecondary)
                      .copyWith(fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ─── Section 1: 근무 정보 ────────────────────────────────
  Widget _buildWorkInfoSection(BuildContext context) {
    final app = widget.application;
    final wd = _workDetail;
    final pay = _paySource;
    final String? deduction = wd?.taxDeductionType ?? app.taxDeductionType;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionTitle(context, '근무 정보'),
        SizedBox(height: ResponsiveHelper.spacing(context, 16)),

        // 근무일 (단기) 또는 근무 기간+요일 (장기)
        if (app.isLongTermApplication) ...[
          _infoRow(context, '근무 기간',
              Text(app.workPeriodDisplay, style: _valueStyle(context))),
          if (app.workDaysDisplay != null)
            _infoRow(context, '근무 요일',
                Text(app.workDaysDisplay!, style: _valueStyle(context))),
        ] else
          _infoRow(context, '근무일',
              Text(FormatHelper.formatDateLong(app.workDate), style: _valueStyle(context))),

        // 근무 시간
        _infoRow(
          context,
          '근무시간',
          // [DU256] 줄바꿈 없는 Row 라 좁은 폭·큰 글자에서 오른쪽으로 넘쳤다(B320 72px, WSG 시험 글꼴 W360 44px).
          //   Wrap — 한 줄에 다 들어가지 않으면 '· 예정 …' 이 다음 줄로 간다.
          Wrap(
            spacing: ResponsiveHelper.spacing(context, 6),
            runSpacing: 2,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              // 레거시 누락 시간은 지어내지 않는다.
              Text(
                  (app.startTime.isEmpty || app.endTime.isEmpty)
                      ? '근무시간 확인 필요'
                      : '${app.startTime} ~ ${app.endTime}',
                  style: _valueStyle(context)),
              if (_netTime.isNotEmpty)
                // [DEVICE-MISMATCH-FIX] 이 값은 예정 시작·종료에서 휴게를 뺀
                //   **예정** 시간이다. 근태가 없는 근무에도 `실근무`라고 해서
                //   실제로 일한 것처럼 읽혔다(DEV 실측 Zdn7).
                // [DU256] grey500(2.68) → textSecondary
                Text(
                  '· 예정 $_netTime',
                  style: ResponsiveHelper.smallStyle(context, color: AppColors.textSecondary),
                ),
            ],
          ),
        ),

        // 급여
        // 예상 단계면 일정 카드와 같은 공통 계약 — 이 지원서의 약속 시각·휴게(null = 모름)로
        //   하루 예상 + 시급(또는 확인 필요). 산정·확정 단계와 비시급은 기존 행(누락 0 은 '급여 확인 필요').
        _infoRow(context, '급여', _wageRow(context, app)),

        // 정산 주기 — 공고 업무 → 연결 계약 스냅샷 → 둘 다 없으면(공고 못 읽음·매칭 실패) '확인 필요'.
        if (pay?.payScheduleTypeLabel.isNotEmpty == true)
          _infoRow(context, '정산',
              Text(pay!.payScheduleTypeLabel, style: _valueStyle(context)))
        else if (wd == null)
          _infoRow(context, '정산',
              Text('정산 정보 확인 필요 · 계약서에서 확인할 수 있어요', style: _valueStyle(context))),

        // 입금 예정
        if (pay?.payScheduleDetail.isNotEmpty == true)
          _infoRow(context, '입금 예정',
              Text(pay!.payScheduleDetail, style: _valueStyle(context))),

        // 공제 방식 — chip을 Align으로 감싸 Expanded 전체 채움 방지
        //   공고 업무가 없으면 지원서 약속 공제(nullable). 레거시 null 은 '공제 없음'으로 바꾸지 않는다.
        if (deduction != null && deduction != InsuranceRateModel.typeNone)
          _infoRow(
            context,
            '공제',
            Align(
              alignment: Alignment.centerLeft,
              child: TaxDeductionBadge.chip(taxDeductionType: deduction),
            ),
          )
        else if (deduction == null)
          _infoRow(context, '공제', Text('공제 확인 필요', style: _valueStyle(context))),
      ],
    );
  }

  // ─── Section 2: 근무 장소 ────────────────────────────────
  Widget _buildLocationSection(BuildContext context) {
    final app = widget.application;
    final biz = _business;
    // 로컬 변수로 추출 — Dart flow analysis가 if 블록 안에서 non-null로 승격
    final bizAddress = biz?.address;
    final bizPhone = biz?.phone;
    final attendLabel = _attendanceLabel(biz?.attendanceType ?? '');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionTitle(context, '근무 장소'),
        SizedBox(height: ResponsiveHelper.spacing(context, 16)),

        // 사업장명 — [DU256] 이름 단위 줄바꿈
        Text(
          TextLayout.identity(app.businessName),
          semanticsLabel: app.businessName,
          style: ResponsiveHelper.bodyStyle(context)
              .copyWith(fontWeight: FontWeight.bold, color: AppColors.textPrimary),
        ),

        // 주소
        if (bizAddress != null && bizAddress.isNotEmpty) ...[
          SizedBox(height: ResponsiveHelper.spacing(context, 4)),
          // [DU256] grey600 → textSecondary, 낱말 단위 줄바꿈
          Text(
            TextLayout.keepWords(bizAddress),
            semanticsLabel: bizAddress,
            style: ResponsiveHelper.bodyStyle(context, color: AppColors.textSecondary),
          ),
        ],

        // 전화 버튼
        if (bizPhone != null && bizPhone.isNotEmpty) ...[
          SizedBox(height: ResponsiveHelper.spacing(context, 12)),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: () => _call(bizPhone),
              icon: const Icon(Icons.phone_outlined, size: 18),
              label: Text('전화하기  $bizPhone'),
              // [DU256] 초록 덮어쓰기(흰 위 2.78) 제거 — 앱 테마 기본 테두리 버튼(브랜드 글자·border 선·높이 48·반경 12).
              style: OutlinedButton.styleFrom(
                padding: EdgeInsets.symmetric(
                  vertical: ResponsiveHelper.spacing(context, 12),
                ),
              ),
            ),
          ),
        ],

        // 출근 인증 방식 (GPS/비콘 — 수동은 표시 안 함)
        if (attendLabel.isNotEmpty) ...[
          SizedBox(height: ResponsiveHelper.spacing(context, 12)),
          _infoRow(context, '출근 인증',
              Text(attendLabel, style: _valueStyle(context))),
        ],

        // 찾아오는 길 (접혀 있음 → 탭 시 서브 시트)
        if (_hasTransportInfo) ...[
          SizedBox(height: ResponsiveHelper.spacing(context, 12)),
          // [DU256] 시안의 정보 줄처럼 흰 면·grey200 선·반경 12, 중립 아이콘·본문색 글자.
          //   Material 이라 눌림 표시가 면 위에 보인다. 터치 높이 48 이상(보통 폭에서 41 이었다).
          Material(
            color: AppColors.surface,
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: const BorderSide(color: AppColors.grey200),
            ),
            child: InkWell(
              onTap: () => _showTransportSheet(context),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    vertical: ResponsiveHelper.spacing(context, 10),
                    horizontal: ResponsiveHelper.spacing(context, 12),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.directions_transit_outlined,
                          size: ResponsiveHelper.iconSize(context, 16),
                          color: AppColors.textSecondary),
                      SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                      Expanded(
                        child: Text(
                          '찾아오는 길',
                          style: ResponsiveHelper.bodyStyle(context, color: AppColors.textPrimary)
                              .copyWith(fontWeight: FontWeight.w600),
                        ),
                      ),
                      Icon(Icons.chevron_right,
                          size: ResponsiveHelper.iconSize(context, 18),
                          color: AppColors.textTertiary),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],

        // 편의 정보 칩 (주차 / 식사)
        if (_hasConvenienceInfo(biz)) ...[
          SizedBox(height: ResponsiveHelper.spacing(context, 12)),
          _buildConvenienceChips(context, biz!),
        ],
      ],
    );
  }

  bool _hasConvenienceInfo(BusinessModel? biz) =>
      biz != null &&
      (biz.parkingAvailable ||
          (biz.mealsProvided?.isNotEmpty == true));

  Widget _buildConvenienceChips(BuildContext context, BusinessModel biz) {
    final chips = <Widget>[];
    if (biz.parkingAvailable) {
      chips.add(_chip(context, Icons.local_parking_outlined, '주차 가능', AppColors.textSecondary));
    }
    final mealsProvided = biz.mealsProvided;
    if (mealsProvided != null && mealsProvided.isNotEmpty) {
      chips.add(_chip(context, Icons.restaurant_outlined,
          '식사 ${mealsProvided.join("·")}', AppColors.textSecondary));
    }
    // [DU256] 줄이 바뀌어도 칩이 붙지 않게 세로 간격
    return Wrap(
        spacing: ResponsiveHelper.spacing(context, 8),
        runSpacing: ResponsiveHelper.spacing(context, 8),
        children: chips);
  }

  Widget _chip(BuildContext context, IconData icon, String label, Color color) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 10),
        vertical: ResponsiveHelper.spacing(context, 5),
      ),
      // [DU256] 알파 info/success(작은 글자 2.5~2.8) → 중립 칩(grey100 면·선 없음·textSecondary).
      //   시안은 편의 정보를 중립으로 둔다.
      decoration: BoxDecoration(
        color: AppColors.grey100,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: ResponsiveHelper.iconSize(context, 13), color: color),
          SizedBox(width: ResponsiveHelper.spacing(context, 4)),
          Text(
            label,
            style: ResponsiveHelper.tinyStyle(context, color: color,
                fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }

  // ─── Section 3: 업무 안내 ────────────────────────────────
  Widget _buildWorkGuideSection(BuildContext context) {
    final wt = _workType;
    final biz = _business;
    final app = widget.application;

    final images = <String>[
      if (wt?.thumbnailUrl != null) wt!.thumbnailUrl!,
      if (wt?.images != null) ...wt!.images!,
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionTitle(context, '업무 안내'),
        SizedBox(height: ResponsiveHelper.spacing(context, 16)),

        // 이미지 슬라이더
        // - 1장: full width, 복수: carousel(다음 사진 일부 노출 → affordance)
        if (images.isNotEmpty) ...[
          SizedBox(
            height: 130,
            child: images.length == 1
                ? ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: ImageHelper.buildCachedImage(
                      images[0],
                      fit: BoxFit.cover,
                      memCacheWidth: 800,
                      memCacheHeight: 520,
                    ),
                  )
                : ListView.builder(
                    scrollDirection: Axis.horizontal,
                    clipBehavior: Clip.none,  // 오른쪽 잘림 없이 다음 사진 affordance
                    itemCount: images.length,
                    itemBuilder: (_, i) => Container(
                      width: 200,  // 컨테이너 너비 < 화면 → 다음 사진 일부 노출
                      margin: EdgeInsets.only(right: ResponsiveHelper.spacing(context, 10)),
                      clipBehavior: Clip.hardEdge,
                      decoration: BoxDecoration(borderRadius: BorderRadius.circular(12)),
                      child: ImageHelper.buildCachedImage(
                        images[i],
                        fit: BoxFit.cover,
                        memCacheWidth: 600,
                        memCacheHeight: 390,
                      ),
                    ),
                  ),
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 16)),
        ],

        // 한 줄 소개 (selectedWorkType은 header에 이미 표시 — 중복 생략)
        // oneLineIntro가 없으면 이 블록 전체 생략 → 바로 상세 항목으로 시작
        if (wt?.oneLineIntro?.isNotEmpty == true) ...[
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              if (app.workTypeIcon != null)
                WorkTypeIcon.buildWithBackground(
                  iconString: app.workTypeIcon!,
                  iconColor: app.workTypeColor ?? '#2196F3',
                  backgroundColor: app.workTypeBackgroundColor ?? '#E3F2FD',
                  size: 12,
                  containerSize: 22,
                )
              else
                Icon(Icons.work_outline,
                    size: ResponsiveHelper.iconSize(context, 16),
                    color: AppColors.grey500),
              SizedBox(width: ResponsiveHelper.spacing(context, 8)),
              Expanded(
                // [DU256] grey600 → textSecondary, 낱말 단위 줄바꿈
                child: _wordsText(
                  wt!.oneLineIntro!,
                  ResponsiveHelper.bodyStyle(context, color: AppColors.textSecondary),
                ),
              ),
            ],
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 4)),
        ],

        // 업무 설명
        if (wt?.description?.isNotEmpty == true) ...[
          SizedBox(height: ResponsiveHelper.spacing(context, 14)),
          _guideItem(context, '업무 설명', wt!.description!),
        ],

        // 주요 업무
        if (wt?.duties?.isNotEmpty == true) ...[
          SizedBox(height: ResponsiveHelper.spacing(context, 12)),
          _guideItem(context, '주요 업무', wt!.duties!),
        ],

        // 근무 환경
        if (wt?.workEnvironment?.isNotEmpty == true) ...[
          SizedBox(height: ResponsiveHelper.spacing(context, 12)),
          _guideItem(context, '근무 환경', wt!.workEnvironment!),
        ],

        // 자격 요건
        if (wt?.requirements?.isNotEmpty == true) ...[
          SizedBox(height: ResponsiveHelper.spacing(context, 12)),
          _guideItem(context, '자격 요건', wt!.requirements!),
        ],

        // 업무 주의사항 (BusinessWorkType)
        if (wt?.precautions?.isNotEmpty == true) ...[
          SizedBox(height: ResponsiveHelper.spacing(context, 12)),
          _guideItem(context, '주의사항', wt!.precautions!),
        ],

        // 준비사항 (Business — neutral, 경고색 없음)
        // 아이콘+진한 레이블로 다른 섹션과 구분감 강화
        if (biz?.precautions?.isNotEmpty == true) ...[
          SizedBox(height: ResponsiveHelper.spacing(context, 12)),
          _guideItemPreparation(context, biz!.precautions!),
        ],
      ],
    );
  }

  Widget _guideItem(BuildContext context, String label, String content) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // [DU256] 라벨 grey500(2.68) → textSecondary, 본문은 낱말 단위 줄바꿈
        Text(
          label,
          style: ResponsiveHelper.smallStyle(context, color: AppColors.textSecondary,
              fontWeight: FontWeight.w600),
        ),
        SizedBox(height: ResponsiveHelper.spacing(context, 4)),
        _wordsText(
          content,
          ResponsiveHelper.bodyStyle(context, color: AppColors.grey700)
              .copyWith(height: 1.55),
        ),
      ],
    );
  }

  /// 준비사항 전용 — 아이콘 + 진한 레이블로 다른 업무 설명 항목과 구분
  Widget _guideItemPreparation(BuildContext context, String content) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              Icons.checklist_rounded,
              size: ResponsiveHelper.iconSize(context, 13),
              color: AppColors.grey600,
            ),
            SizedBox(width: ResponsiveHelper.spacing(context, 4)),
            Text(
              '준비사항',
              style: ResponsiveHelper.smallStyle(context,
                  color: AppColors.grey700, fontWeight: FontWeight.w700),
            ),
          ],
        ),
        SizedBox(height: ResponsiveHelper.spacing(context, 4)),
        _wordsText( // [DU256] 낱말 단위 줄바꿈
          content,
          ResponsiveHelper.bodyStyle(context, color: AppColors.grey700)
              .copyWith(height: 1.55),
        ),
      ],
    );
  }

  // ─── Section 4: 관리자 안내 ─────────────────────────────
  Widget _buildManagerNoteSection(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionTitle(context, '관리자 안내'),
        SizedBox(height: ResponsiveHelper.spacing(context, 12)),
        Container(
          width: double.infinity,
          padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 14)),
          decoration: BoxDecoration(
            color: AppColors.grey50,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: AppColors.grey200), // [DU256] 하드코딩 → grey200
          ),
          child: _wordsText( // [DU256] 낱말 단위 줄바꿈
            _confirmMessage,
            ResponsiveHelper.bodyStyle(context, color: AppColors.grey700)
                .copyWith(height: 1.55),
          ),
        ),
      ],
    );
  }

  // ─── 찾아오는 길 서브 시트 ──────────────────────────────
  Future<void> _showTransportSheet(BuildContext context) async {
    final biz = _business;
    if (biz == null) return;

    await DialogHelper.showSheet<void>(
      context,
      isScrollControlled: true,
      useRootNavigator: true,  // 루트 네비게이터로 열어 BottomNav dim 유지
      builder: (ctx) => _TransportSheet(business: biz),
    );
  }

  // ─── 공통 위젯 ─────────────────────────────────────────
  Widget _sectionTitle(BuildContext context, String title) {
    // [DU256] 섹션 제목 17 → 16 bold 본문색(S010·S045·S082·S040 과 같음). 짧은 고정 문구라 낱말 결합은 넣지 않는다.
    return Text(
      title,
      style: ResponsiveHelper.subtitleStyle(context)
          .copyWith(fontSize: 16, fontWeight: FontWeight.bold, color: AppColors.textPrimary),
    );
  }

  /// 평탄한 Label / Value 행
  ///   [DU256] 라벨 grey500(2.68) → textSecondary.
  ///   글자 1.3배 이상이면 라벨 위·값 아래로 세운다(help_faq_management 와 같은 기준) —
  ///   80 폭 라벨 열에서 '근무시간'·'근무일'이 음절로 끊겼다.
  Widget _infoRow(BuildContext context, String label, Widget value) {
    final labelText = Text(
      label,
      style: ResponsiveHelper.smallStyle(context, color: AppColors.textSecondary),
    );
    final stacked = MediaQuery.textScalerOf(context).scale(10) >= 13;
    return Padding(
      padding: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 10)),
      child: stacked
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                labelText,
                SizedBox(height: ResponsiveHelper.spacing(context, 2)),
                value,
              ],
            )
          : Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(width: ResponsiveHelper.spacing(context, 80), child: labelText),
                Expanded(child: value),
              ],
            ),
    );
  }

  TextStyle _valueStyle(BuildContext context) =>
      ResponsiveHelper.bodyStyle(context, color: AppColors.textPrimary)
          .copyWith(fontWeight: FontWeight.w500);

  /// [DU256] 낱말 단위로 줄을 바꾸는 본문(읽기 프로그램에는 원문을 준다).
  Widget _wordsText(String s, TextStyle style) =>
      Text(TextLayout.keepWords(s), semanticsLabel: s, style: style);

  Future<void> _call(String phone) async {
    final uri = Uri.parse('tel:$phone');
    if (await canLaunchUrl(uri)) await launchUrl(uri);
  }
}

// ─── 구분선 ────────────────────────────────────────────────
class _Divider extends StatelessWidget {
  const _Divider();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.symmetric(
        vertical: ResponsiveHelper.spacing(context, 20),
      ),
      child: const Divider(height: 1, color: AppColors.grey200), // [DU256] 하드코딩 → grey200
    );
  }
}

// ─── 찾아오는 길 서브 시트 ─────────────────────────────────
class _TransportSheet extends StatelessWidget {
  final BusinessModel business;

  const _TransportSheet({required this.business});

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.75,
      ),
      decoration: const BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Handle
          Container(
            margin: EdgeInsets.only(top: ResponsiveHelper.spacing(context, 12)),
            width: ResponsiveHelper.spacing(context, 40),
            height: 4,
            decoration: BoxDecoration(
              color: AppColors.grey300,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          // Header
          Padding(
            padding: EdgeInsets.symmetric(
              horizontal: ResponsiveHelper.spacing(context, 20),
              vertical: ResponsiveHelper.spacing(context, 16),
            ),
            child: Row(
              children: [
                Icon(Icons.directions_transit_outlined,
                    size: ResponsiveHelper.iconSize(context, 20),
                    color: AppColors.textSecondary), // [DU256] 중립 아이콘
                SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                Expanded(
                  child: Text(
                    '찾아오는 길',
                    style: ResponsiveHelper.subtitleStyle(context)
                        .copyWith(fontWeight: FontWeight.bold),
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close),
                  color: AppColors.textSecondary, // [DU256] grey400(1.9) → 읽히는 중립 아이콘
                ),
              ],
            ),
          ),
          const Divider(height: 1, color: AppColors.grey200), // [DU256] 하드코딩 → grey200
          // Content
          Flexible(
            child: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(
                ResponsiveHelper.spacing(context, 20),
                ResponsiveHelper.spacing(context, 20),
                ResponsiveHelper.spacing(context, 20),
                ResponsiveHelper.spacing(context, 32),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // 주소
                  if (business.address.isNotEmpty) ...[
                    Text(
                      '주소',
                      style: ResponsiveHelper.smallStyle(context, // [DU256] grey500 → textSecondary
                          color: AppColors.textSecondary, fontWeight: FontWeight.w600),
                    ),
                    SizedBox(height: ResponsiveHelper.spacing(context, 6)),
                    Text( // [DU256] 낱말 단위 줄바꿈
                      TextLayout.keepWords(business.address),
                      semanticsLabel: business.address,
                      style: ResponsiveHelper.bodyStyle(context, color: AppColors.grey700),
                    ),
                    SizedBox(height: ResponsiveHelper.spacing(context, 20)),
                  ],

                  // 교통편 이미지
                  if (business.transportImageUrls?.isNotEmpty == true) ...[
                    SizedBox(
                      height: 160,
                      child: ListView.builder(
                        scrollDirection: Axis.horizontal,
                        itemCount: business.transportImageUrls!.length,
                        itemBuilder: (_, i) => Container(
                          width: 220,
                          margin: EdgeInsets.only(
                              right: ResponsiveHelper.spacing(context, 10)),
                          clipBehavior: Clip.hardEdge,
                          decoration:
                              BoxDecoration(borderRadius: BorderRadius.circular(12)),
                          child: ImageHelper.buildCachedImage(
                            business.transportImageUrls![i],
                            fit: BoxFit.cover,
                            memCacheWidth: 660,
                            memCacheHeight: 480,
                          ),
                        ),
                      ),
                    ),
                    SizedBox(height: ResponsiveHelper.spacing(context, 16)),
                  ],

                  // 찾아오는 길 안내 텍스트 (transportDescription = 교통/경로 자유서술)
                  if (business.transportDescription?.isNotEmpty == true) ...[
                    Text(
                      '찾아오는 길 안내',
                      style: ResponsiveHelper.smallStyle(context, // [DU256] grey500 → textSecondary
                          color: AppColors.textSecondary, fontWeight: FontWeight.w600),
                    ),
                    SizedBox(height: ResponsiveHelper.spacing(context, 6)),
                    Text( // [DU256] 낱말 단위 줄바꿈
                      TextLayout.keepWords(business.transportDescription!),
                      semanticsLabel: business.transportDescription,
                      style: ResponsiveHelper.bodyStyle(context, color: AppColors.grey700)
                          .copyWith(height: 1.55),
                    ),
                    SizedBox(height: ResponsiveHelper.spacing(context, 16)),
                  ],

                  // 주차 안내
                  Row(
                    children: [
                      Icon(
                        business.parkingAvailable
                            ? Icons.check_circle_outline
                            : Icons.cancel_outlined,
                        size: ResponsiveHelper.iconSize(context, 16),
                        // [DU256] success(2.78)·grey400 → successDark·textTertiary
                        color: business.parkingAvailable
                            ? AppColors.successDark
                            : AppColors.textTertiary,
                      ),
                      SizedBox(width: ResponsiveHelper.spacing(context, 6)),
                      Text(
                        business.parkingAvailable ? '주차 가능' : '주차 불가',
                        style: ResponsiveHelper.bodyStyle(
                          context,
                          // [DU256] success(2.78)·grey500 → successDark·textSecondary
                          color: business.parkingAvailable
                              ? AppColors.successDark
                              : AppColors.textSecondary,
                        ).copyWith(fontWeight: FontWeight.w500),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
