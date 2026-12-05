// [A7 표시 공통 재발 방지 · 2026-12-03] 상태 문구·색·금액 표기를 화면마다 따로 정하는 옛 꼴을 막는다.
//
//   규칙(판정은 tools/arch/presentation_scan.dart — 전수 목록 a7/inv_status.tsv · inv_plain.tsv 와 같은 스캐너 · 주석 제외):
//     status_branch — 업무 상태 값으로 갈라(case · => · == · 맵 키) 한글 문구·색·아이콘을 내는 줄.
//                     대신 `StatusPresentations.ofApplication(raw)` 등(lib/presentation/status_tables.dart)의
//                     `.label` · `.short` · `.fg/.bg` · `.icon` · `.badge()`.
//     hard_color    — `Color(0x…)` · `Color.fromARGB/RGBO` · `Colors.<이름>`(transparent 제외). 대신 AppColors · 상태면 StatusTone.
//     money_format  — `NumberFormat` · 천 단위 정규식 · `'${…}원'`. 대신 `Money.won` · `Money.number` · `Money.wonOrDash`.
//     digits_format — 전화·사업자번호 손 자르기. 대신 `DisplayFormat.phone` · `DisplayFormat.businessNumber`.
//   세지 않음: 로그·예외 문장 · (상태 갈래만) 토스트·스낵바 · 줄 또는 바로 윗줄 `// presentation-ok: <사유>`.
//   판정의 집 lib/presentation/ · 색 토큰의 집 lib/theme/ 은 제외.
//
//   기준선 모드: 현재 위반을 test/arch/baselines/presentation.T1.txt + presentation.T2.txt(트랙별 · `규칙|파일|개수`)를 합친 값과 **정확히** 비교한다
//     (장치 test/arch/support/arch_baseline.dart · judgment-pending 표식 · 엄격 범위 포함 · R0-T2).
//     · 새 위반(새 파일 · 개수 증가) → 실패.  · 줄었는데 기준선에 남음 → 실패(기준선을 줄인다).
//   ③에서 도메인마다 표·Money 로 옮겨 0 이 되면 줄을 지운다. 빈 기준선 = 엄격 모드.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support/arch_baseline.dart';

import '../../tools/arch/presentation_scan.dart';

final _presentationOk = RegExp(r'presentation-ok:');

/// 한 파일의 위반 지점 — presentationRuleCounts 와 같은 판정
///   (status_branch·money_format·digits_format = 줄 · hard_color = 개수 · presentation-ok 줄/윗줄 제외 · 표시의 집 0).
List<ArchSite> scanSites(String path, String src) {
  if (presentationHome(path)) return const [];
  final raw = src.split('\n');
  bool ok(int line1) {
    final i = line1 - 1;
    return _presentationOk.hasMatch(raw[i]) || (i > 0 && _presentationOk.hasMatch(raw[i - 1]));
  }

  final branch = <int>{
    for (final s in scanStatusSites(path, src))
      if (s.presents && s.domain != 'misc' && !ok(s.line)) s.line,
  };
  final money = <int>{};
  final digits = <int>{};
  final out = <ArchSite>[for (final l in branch) ArchSite('status_branch', l)];
  for (final p in scanPlainSites(path, src)) {
    if (ok(p.line)) continue;
    if (p.kind == 'hard_color') out.add(ArchSite('hard_color', p.line));
    if (p.kind == 'money_format' && money.add(p.line)) out.add(ArchSite('money_format', p.line));
    if (p.kind == 'digits_format' && digits.add(p.line)) out.add(ArchSite('digits_format', p.line));
  }
  return out;
}

ArchFileScan scanFileSites(String path, String src) => scanWithSites(src, scanSites(path, src));


void main() {
  group('[A7-ARCH] 표시 공통 구조 시험(기준선 모드)', () {
    test('ARCH-0a 검출기 — 양성(옛 꼴)', () {
      const src = r'''
class S {
  String label(String s) {
    switch (s) {
      case AppStatus.confirmed:
        return '확정됨';
      case 'PENDING':
        return '대기';
    }
    return '';
  }
  Color c(AttendanceModel a) => a.status == AttendanceModel.statusNoShow ? AppColors.errorDark : AppColors.grey600;
  static const _m = {'pending_worker': '서명 대기'};
  IconData i(ContractStatus s) => switch (s) { ContractStatus.voided => Icons.block, _ => Icons.check };
  final a = const Color(0xFF123456);
  final b = Colors.white;
  final f = NumberFormat('#,###');
  String w(int n) => '${FormatHelper.formatNumber(n)}원';
  String p(String d) => '${d.substring(0, 3)}-${d.substring(3, 7)}-${d.substring(7)}';
}
''';
      expect(presentationRuleCounts('lib/screens/x.dart', src),
          {'status_branch': 5, 'hard_color': 2, 'money_format': 2, 'digits_format': 1});
    });

    test('ARCH-0b 검출기 — 음성(주석·문자열·투명·판정만·로그·예외·토스트·표식·표 사용)', () {
      const src = r'''
// case AppStatus.confirmed: return '확정'; Color(0xFF000000) Colors.white '${n}원'
class S {
  final t = 'status == "PENDING" 이면 Colors.white 로 원 단위';
  final c = Colors.transparent;
  bool ok(String s) => s == AppStatus.confirmed || s == 'PENDING';
  void g(String s) {
    if (s == AppStatus.rejected) throw StateError('이미 거절된 지원서');
    if (s == AppStatus.autoCanceled) {
      ToastHelper.showInfo('이미 자동취소된 지원입니다');
      return;
    }
    if (s == 'CONFIRMED') debugPrint('확정 $s ${n}원');
    // presentation-ok: 이 화면만의 설명 문장(표의 문구가 아님)
    final x = s == AppStatus.invited ? '초대에 답해 주세요' : '';
  }
  Widget b(String s) => StatusPresentations.ofApplication(s).badge();
  Color k(String s) => StatusPresentations.ofApplication(s).fg;
  String m(int n) => Money.won(n);
  final y = AppColors.successDark;
}
''';
      expect(presentationRuleCounts('lib/screens/x.dart', src), isEmpty);
    });

    test('ARCH-0c 판정의 집 제외 · 저장 값 변환만 하는 갈래는 세지 않음', () {
      expect(presentationRuleCounts('lib/presentation/status_tables.dart', "case 'PENDING': return '대기'; Color(0xFF000000)"),
          isEmpty);
      expect(presentationRuleCounts('lib/theme/app_colors.dart', 'static const Color x = Color(0xFF000000);'), isEmpty);
      const conv = r'''
String value(ContractStatus s) {
  switch (s) {
    case ContractStatus.pendingEmployer: return 'pending_employer';
    case ContractStatus.voided: return 'voided';
  }
}
''';
      expect(presentationRuleCounts('lib/models/core/x.dart', conv), isEmpty);
    });

    registerArchBaselineTests(
      name: 'presentation',
      scanFile: scanFileSites,
      sites: scanSites,
      reference: presentationRuleCounts,
      fixHint: 'StatusPresentations · Money · DisplayFormat(lib/presentation/presentation.dart) · AppColors 를 쓰세요 (표에 둘 수 없는 이 화면만의 문장이면 `// presentation-ok: <사유>`)',
    );

    test('ARCH-2 판정의 집이 있고 앱 시작점에서 닿는다', () {
      for (final f in ['status_presentation.dart', 'status_tables.dart', 'money_format.dart']) {
        expect(File('lib/presentation/$f').existsSync(), isTrue, reason: f);
        expect(File('lib/presentation/presentation.dart').readAsStringSync(), contains("export '$f';"));
      }
      expect(File('lib/main.dart').readAsStringSync(), contains("export 'presentation/presentation.dart';"));
    });
  });
}
