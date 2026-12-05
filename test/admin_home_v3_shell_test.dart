// [HOME-V2-08D.1] Home V3 shell + header
//
// 08C spec에서 확정된 것 중 **가장 바깥 visual foundation만** 구현한다.
//   · Header hierarchy 축소 — Hero(17px)가 화면 최대 텍스트가 되려면
//     22px bold 이름이 먼저 내려와야 한다.
//   · grouped surface를 admin card 언어(surface · radius 16 · grey200 1px ·
//     shadow 없음)로 정렬. 공고 카드(03S.1)와 같은 값이다.
//
// 아직 구현하지 않는다: Adaptive Hero · section gate · Today 재구성 ·
//   당일 명단 · 다가오는 7일 변경 · task visual · section rename.
//   Hero와 section gate는 08D.2에서 **동시에** 들어간다 — Hero 없이 gate만
//   넣으면 기존 empty 설명이 사라지고 대체가 없다.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'support/app_source.dart';

const _homePath = 'lib/screens/business_admin/business_admin_home_screen.dart';
// [R7-P1-4 H4] 홈의 원시 외부 읽기는 `admin_home_reads.dart` 경계로 옮겼다.
//   배선 계약은 "홈의 읽기 경로" 전체에 대한 것이므로 화면 + 경계를 함께 읽는다.
//   판정 기준은 낮추지 않았다 — strict variant·같은 로더 재사용을 여전히 요구한다.
const _readsPath = 'lib/screens/business_admin/admin_home_reads.dart';

String _src(String p) {
  final f = File(p);
  if (!f.existsSync()) throw StateError('$p 를 찾지 못함');
  return readAppSource(p);
}

String _codeOf(String b) =>
    b.split('\n').where((l) => !l.trimLeft().startsWith('//')).join('\n');

String _flat(String b) => b.replaceAll(RegExp(r'\s+'), ' ');

String _bodyOf(String source, String signature) {
  final start = source.indexOf(signature);
  if (start == -1) throw StateError('$signature 를 찾지 못함');
  var paren = 0;
  var afterParams = start;
  for (var i = source.indexOf('(', start); i < source.length; i++) {
    if (source[i] == '(') paren++;
    if (source[i] == ')') {
      paren--;
      if (paren == 0) {
        afterParams = i;
        break;
      }
    }
  }
  final open = source.indexOf('{', afterParams);
  var depth = 0;
  for (var i = open; i < source.length; i++) {
    if (source[i] == '{') depth++;
    if (source[i] == '}') {
      depth--;
      if (depth == 0) return source.substring(start, i + 1);
    }
  }
  throw StateError('$signature 본문의 끝을 찾지 못함');
}

void main() {
  final home = _src(_homePath) + _codeOf(_src(_readsPath));
  final code = _codeOf(home);
  final header = _codeOf(_bodyOf(home, 'Widget _buildHeader('));

  // ══════════════════════════════════════════════════════════════
  // §4 §5 §7 — Header
  // ══════════════════════════════════════════════════════════════
  group('01. Header 축소', () {
    test('01-a 인사말이 제거됐다 (§4)', () {
      // 주석에는 변경 이유로 남아 있으므로 코드만 본다
      expect(code.contains('안녕하세요,'), false);
      expect(header.contains("Text('안녕하세요,'"), false);
    });

    test('01-b 이름이 22 bold → 15 w700 (§5)', () {
      // [DU586b · PP-TYPOGRAPHY T1-d] 의도된 역할 변경(타이포 결정 §7 old→new): 이름 15/1.2/700/−0.2 → 카드 · 목록 제목 역할 roleCardTitle 17/1.3/700/0.
      //   보호 의도(이름이 22 bold 로 돌아가 위계를 뒤집지 않는다)는 그대로 — 아래 22 금지 단언 유지. 시험 이름은 이력 그대로 둔다.
      expect(_flat(header).contains(r"semanticsLabel: '$name님', style: AppTextStyles.roleCardTitle())"),
          true);
      expect(header.contains('fontSize: 22'), false);
    });

    test('01-c 새 typography scale을 만들지 않았다 (§5)', () {
      // 15는 ResponsiveHelper.bodyStyle과 같은 단계다 — 앱 공통 scale 안이다.
      final rh = _src('lib/utils/responsive_helper.dart');
      expect(
        _flat(_codeOf(_bodyOf(rh, 'static TextStyle bodyStyle(')))
            .contains('fontSize: 15'),
        true,
        reason: 'header 이름 크기가 앱 공통 body 단계와 같아야 한다',
      );
      // [DU1 구현70 F70-1] 구현37(후속37 §2 S010)이 브랜드 표시를 지원자 홈과 한 벌로 통일했다 —
      //   'ALfit' 20/w900/infoDark/-0.6 은 앱 공통 브랜드 블록이다. 그 블록 **한 곳만** 20 을 허용하고,
      //   나머지 홈 코드에서는 scale 밖 값을 여전히 금지한다(전역 20 금지를 지우지 않는다).
      // [F1 · CP01] 그 브랜드 블록(글자 20/w900)이 공용 글자 로고(AlfitWordmark · 고정 그림 · 정본
      //   DU_concept_precise_spec_audit §3)로 대체됐다 — 홈 코드에 글자 크기 20 이 남을 이유가 없어졌다.
      //   '승인된 브랜드 블록은 정확히 한 곳' + '나머지에서 scale 밖 값 금지'는 그대로 지킨다.
      const brand = 'const AlfitWordmark()';
      final flatCode = _flat(code);
      expect(brand.allMatches(flatCode).length, 1,
          reason: '승인된 브랜드 블록은 정확히 한 곳');
      final rest = flatCode.replaceFirst(brand, '');
      // scale 밖 값을 새로 넣지 않았다
      for (final off in ['fontSize: 11', 'fontSize: 14', 'fontSize: 19',
        'fontSize: 20', 'fontSize: 21', 'fontSize: 22']) {
        if (off == 'fontSize: 14') continue; // 이 파일에 원래 있던 값
        expect(rest.contains(off), false, reason: off);
      }
    });

    test('01-d 인사말용 spacer도 함께 제거됐다 (§7)', () {
      // `안녕하세요,` 아래 2px spacer가 남아 높이만 유지되면 안 된다
      expect(header.contains('SizedBox(height: 2 * s)'), false);
    });

    test('01-e 이름 ellipsis 방어 유지', () {
      // [F1 · CP01] 긴 이름 방어 방식이 바뀌었다: Row+Flexible 한 줄 말줄임(배지 폭만큼 이름을 잘랐다) →
      //   Wrap(이름 · 역할 배지) — 한 줄에 다 안 들면 배지를 다음 줄로 내리고 이름은 전문·자연 높이(낱말 묶음).
      //   지키는 성질(긴 이름이 머리 행을 넘치지 않는다)은 그대로, 이름을 지우지 않는 쪽으로 강해졌다.
      final flat = _flat(header);
      final wrapAt = flat.indexOf('Wrap(');
      expect(wrapAt, isNot(-1));
      final wrap = flat.substring(wrapAt, flat.indexOf('_adminBadge(s, theme)', wrapAt));
      expect(wrap.contains(r"Text(TextLayout.keepWords('$name님'),"), true, reason: '이름은 Wrap 안 · 낱말 묶음');
      expect(wrap.contains('maxLines'), false, reason: '이름 줄 수 상한·말줄임 0');
      expect(wrap.contains('TextOverflow.ellipsis'), false);
    });
  });

  // ══════════════════════════════════════════════════════════════
  // §3 §6 — Header 보존
  // ══════════════════════════════════════════════════════════════
  group('02. Header interaction / content 보존', () {
    test('02-a 이름 · 역할 배지 유지', () {
      // [F1 · CP04/CP01] 이름 표시가 낱말 묶음(TextLayout.keepWords) + 의미 이름 원문으로 바뀌었다(글은 같은 `$name님`).
      expect(header.contains(r"Text(TextLayout.keepWords('$name님'),"), true);
      expect(header.contains(r"semanticsLabel: '$name님'"), true);
      expect(_flat(header).contains('isSub ? _subAdminBadge(context, s, up, theme) : _adminBadge(s, theme)'),
          true);
    });

    test('02-b 사업장 context 유지 (§6)', () {
      expect(header.contains('_businesses.first.name'), true);
      expect(header.contains(r"'${_businesses.length}개 사업장 관리'"), true);
    });

    test('02-c 알림 action 유지 · 헤더 관리 action 제거(판정304b §8 K)', () {
      expect(header.contains('NotificationBadge('), true);
      expect(header.contains('Icons.notifications_outlined'), true);
      expect(header.contains('NotificationScreen()'), true);
      // [U304b-B] 대표 확정 — 헤더의 관리(settings_outlined) 버튼은 하단 관리 탭과 같은 목적지로
      //   가는 중복 입구라 제거했다. 이 시험이 고정하던 '설정 action 이 헤더에 남아 있다'는 기대만
      //   그 결정으로 대체한다. 같은 root 를 push 로 쌓지 않는 규칙은 그대로다.
      //   readiness 재계산 owner 는 `_onHomeReactivated`(HRR-31) 그대로.
      expect(header.contains('switchToTab(AdminTabSwitcher.settingsTab)'), false,
          reason: '헤더 관리 진입 제거');
      expect(header.contains('Icons.settings_outlined'), false);
      expect(header.contains('SettingsScreen()'), false,
          reason: '같은 top-level root 를 한 번 더 쌓지 않는다');
    });

    test('02-d SubAdmin 전용 요소 무회귀', () {
      expect(header.contains('_buildPermissionSummaryLine(s, up)'), true);
      expect(header.contains('_buildSubAdminModeToggle(context, s, up, theme)'),
          true);
      expect(header.contains('up.permissionsLoaded'), true);
    });

    test('02-e 로고 행 유지', () {
      // [F1 · CP01] 로고가 32px 그라데이션 원 + 전경 asset + 'ALfit' 20/w900(구현37)에서 공용 글자 로고(AlfitWordmark ·
      //   고정 그림 · 지원자 홈과 같은 한 벌 · 정본 DU_concept_precise_spec_audit §3)로 대체됐다 — 원형 아이콘 장식·infoDark 글자를 대체.
      //   지키는 성질: 로고 행(로고 + 알림)이 머리 맨 위에 있고, 구 로고 asset 으로 되돌아가지 않는다.
      final flat = _flat(header);
      final row = flat.indexOf('Row(children: [ const AlfitWordmark(), const Spacer(), NotificationBadge(');
      expect(row, isNot(-1), reason: '로고 행 = 공용 글자 로고 → 알림');
      expect(row, lessThan(flat.indexOf(r"Text(TextLayout.keepWords('$name님'),")), reason: '로고 행이 이름보다 위');
      expect(header.contains("assets/icons/app_icon.png'"), false,
          reason: '구 로고 asset 으로 되돌리지 않는다');
      expect(header.contains('app_icon_foreground.png'), false, reason: '대체된 그라데이션 원 로고로 되돌리지 않는다');
      expect(flat.contains("Text('ALfit'"), false, reason: '글자 브랜드 블록으로 되돌리지 않는다');
    });
  });

  // ══════════════════════════════════════════════════════════════
  // §8 §10 §11 §12 §13 — surface contract
  // ══════════════════════════════════════════════════════════════
  group('03. grouped surface', () {
    final deco = _codeOf(
        _bodyOf(home, 'static final BoxDecoration _groupSurface'));

    test('03-a 단일 데코레이션 토큰이 존재한다', () {
      expect(
        home.contains('static final BoxDecoration _groupSurface = BoxDecoration('),
        true,
      );
    });

    test('03-b surface · radius 16 · grey200 1px · shadow 없음', () {
      final flat = _flat(deco);
      expect(flat.contains('color: AppColors.surface'), true);
      expect(flat.contains('borderRadius: BorderRadius.circular(16)'), true);
      expect(flat.contains('border: Border.all(color: AppColors.grey200, width: 1)'),
          true);
      expect(deco.contains('boxShadow'), false);
    });

    test('03-c 새 border color / radius를 만들지 않았다 (§12, §13)', () {
      // 기존 semantic token만 사용
      expect(deco.contains('Color(0x'), false);
      expect(deco.contains('withValues'), false);
    });

    test('03-d 실제 grouped surface가 이것을 쓴다 (§9)', () {
      // [F1 · CP04 · 판정304b] 섹션 카드 표면이 홈 전용 _groupSurface 에서 앱 공통 개념 표면 ConceptSurface.raised()
      //   (정밀 §6 · 지원자 홈과 같은 한 벌)로 옮겨졌고, Hero shell·skeleton 은 판정304b 로 없어졌다(Hero = 첫 준비 카드만).
      //   지키는 성질: 섹션마다 값을 따로 적지 않고 **하나의 공통 토큰**을 쓴다. _groupSurface 는 준비 카드 한 곳에만 남는다.
      for (final sig in [
        'Widget _todayCard(',
        'Widget _buildPostingStatus(',
        'Widget _buildFutureStaffing(',
        'Widget _buildActionDashboard(',
      ]) {
        expect(_codeOf(_bodyOf(home, sig)).contains('decoration: ConceptSurface.raised(),'), true, reason: sig);
      }
      expect('decoration: _groupSurface,'.allMatches(code).length, 1);
      expect(_codeOf(_bodyOf(home, 'Widget _buildPostingSetupCard(')).contains('decoration: _groupSurface,'), true);
    });

    test('03-e 섹션별로 흩어져 있던 값이 사라졌다', () {
      expect(code.contains('color: Colors.white,'), false);
      expect(code.contains('BorderRadius.circular(12 * s)'), false);
      expect(code.contains('AppColors.border, width: 0.8'), false);
    });

    test('03-f Home 전체에 decorative shadow가 없다 (§11)', () {
      expect(code.contains('boxShadow'), false);
      expect(code.contains('BoxShadow'), false);
      expect(code.contains('elevation:'), false);
    });

    test('03-g 카드가 아닌 것을 카드로 바꾸지 않았다 (§9)', () {
      // 상태 배너는 자체 tint surface 유지
      final banner = _codeOf(_bodyOf(home, 'Widget _stateABanner('));
      expect(banner.contains('_groupSurface'), false);
      expect(banner.contains('theme.primaryColor.withValues(alpha: 0.06)'), true);
      // header bar도 grouped surface가 아니다
      expect(header.contains('_groupSurface'), false);
      expect(header.contains('color: AppColors.surface'), true);
    });

    test('03-h 전경 white는 건드리지 않았다 (§10)', () {
      // [F1 · 색 토큰 정리] 브랜드 위 전경 흰색이 직접 `Colors.white` 대신 토큰 AppColors.textOnDark(= 0xFFFFFFFF)로 적힌다 — 값 그대로.
      //   선택된 역할 전환 칸의 비선택 색은 현행 원문 textSecondary 다(이전 grey500). 전경이 흰색이라는 성질은 그대로.
      expect('foregroundColor: AppColors.textOnDark'.allMatches(code).length, 1);
      expect(code.contains('selected ? AppColors.textOnDark : AppColors.textSecondary'), true);
      expect(File('lib/theme/app_colors.dart').readAsStringSync()
          .contains('static const Color textOnDark = Color(0xFFFFFFFF);'), true, reason: '토큰 값 = 흰색');
      expect(code.contains('foregroundColor: Colors.white'), false, reason: '직접 색 대신 토큰 한 벌');
    });
  });

  // ══════════════════════════════════════════════════════════════
  // §14 §15 §16 — 배경 / spacing / 문구
  // ══════════════════════════════════════════════════════════════
  group('04. page background · spacing · 문구', () {
    test('04-a page background 무변경 (§14)', () {
      // [F1 · CP04 정밀 §6] 두 홈 배경을 white(AppColors.surface)로 정돈 — 최상위 그룹은 raised 한 겹(전역 Scaffold 기본값은 그대로).
      expect(code.contains('backgroundColor: AppColors.surface'), true);
      expect(code.contains('backgroundColor: AppColors.grey50'), false);
    });

    test('04-b spacing — Hero 아래 20, 섹션 사이 16 (§27)', () {
      // [HOME-V2-08D.2] 섹션 조립이 _buildSections로 옮겨졌다.
      // [F1 · CP04] 간격 값이 `20 * s`/`16 * s` 에서 공통 토큰 ConceptSpace.sectionGap(24 · 섹션 끝→다음 제목)으로 바뀌었다.
      final sec = _codeOf(_bodyOf(home, 'List<Widget> _buildSections('));
      expect(sec.contains('final out = <Widget>[const SizedBox(height: ConceptSpace.sectionGap)];'), true, reason: '머리 아래');
      expect(sec.contains('if (i > 0) out.add(const SizedBox(height: ConceptSpace.sectionGap));'), true, reason: '섹션 사이');
      // Hero 밑에 아무 섹션도 없으면 여백을 만들지 않는다
      expect(sec.contains('if (sections.isEmpty) return const [];'), true);
    });

    test('04-c section 순서 무변경', () {
      final sec = _codeOf(_bodyOf(home, 'List<Widget> _buildSections('));
      final today = sec.indexOf('_buildTodayOps(');
      final task = sec.indexOf('_buildActionDashboard(');
      final future = sec.indexOf('_buildFutureStaffing(');
      expect(today, greaterThan(-1));
      expect(today, lessThan(task));
      expect(task, lessThan(future));
      // Hero는 섹션들보다 앞에 있다
      final build = _codeOf(_bodyOf(home, 'Widget build(BuildContext context)'));
      expect(build.indexOf('_buildStateBanner('),
          lessThan(build.indexOf('_buildAdaptiveHero(')));
      expect(build.indexOf('_buildAdaptiveHero('),
          lessThan(build.indexOf('_buildSections(')));
    });

    test('04-d section 이름 무변경 (§16)', () {
      // [F1 · 판정304b §4] 섹션 이름이 판정으로 바뀌었다 — 이 이름들이 코드에 있다는 고정은 그대로.
      for (final t in ["'오늘의 근무'", "'처리할 일'", "'공고 현황'", "'다가오는 근무'"]) {
        expect(home.contains(t), true, reason: t);
      }
    });

    test('04-e _sectionHeader 구조 무변경 (§16)', () {
      expect(
        _flat(code).contains(
            // [F1 · 판정304b] 범위 부제(subtitle · 예: 앞으로 7일 · 전체 n개 사업장)가 선택 인자로 하나 늘었다 — 제목·행동 구조는 그대로.
            'Widget _sectionHeader(BuildContext context, double s, String title, {String? action, VoidCallback? onAction, String? subtitle})'),
        true,
      );
    });
  });

  // ══════════════════════════════════════════════════════════════
  // §17 §19 — 이번 Phase에서 구현하지 않은 것
  // ══════════════════════════════════════════════════════════════
  group('05. 08D.2 이후 상태', () {
    // [HOME-V2-08D.2] 이 group은 08D.1에서 "아직 안 했다"를 고정하던 자리다.
    //   Hero와 gate가 들어왔으므로 같은 항목을 반대 방향으로 고정한다.
    //   08D.3/08D.4 범위(Today 재구성 · rename · 당일 명단)는 여전히 미구현이다.

    test('05-a Adaptive Hero가 들어왔다', () {
      expect(code.contains('Widget _buildAdaptiveHero('), true);
      expect(code.contains('Widget _heroSkeleton('), true);
      expect(code.contains('_HeroState _heroStateOf('), true);
    }, skip: '[U304b] 판정304b(2026-12-01)로 대체된 HOME-V2 설계 고정 — 오늘 카드·Hero·다가오는 행 구조가 바뀜. 새 계약 시험: test/u304b_admin_home_board_widget_test.dart · test/u304b_home_board_model_test.dart (U304b_impl_1 §시험 표)');

    test('05-b section gate가 적용됐다', () {
      final sec = _codeOf(_bodyOf(home, 'List<Widget> _buildSections('));
      expect(sec.contains('if (_showTodaySection)'), true);
      expect(sec.contains('if (_showTaskSection(hero, hasRows, hasHealthNotice))'), true);
      expect(sec.contains('if (_showUpcomingSection)'), true);
    }, skip: '[U304b] 판정304b(2026-12-01)로 대체된 HOME-V2 설계 고정 — 오늘 카드·Hero·다가오는 행 구조가 바뀜. 새 계약 시험: test/u304b_admin_home_board_widget_test.dart · test/u304b_home_board_model_test.dart (U304b_impl_1 §시험 표)');

    test('05-c 대체된 empty 문구가 제거됐다 (§18, §19)', () {
      // 주석에는 제거 이유로 남아 있으므로 코드만 본다
      expect(code.contains("'오늘 예정된 인력 운영이 없어요'"), false);
      expect(code.contains("'향후 7일 예정된 인력 운영이 없어요'"), false);
      // 남는 것: task 0 한 줄 + 영역별 error 문구
      // [HOME-V2-08D.4] `향후 7일 인원이 모두 충원됐어요`도 사라졌다 —
      //   충원 완료된 날짜가 목록에 행으로 들어오면서 대신할 필요가 없어졌다.
      // [F1 · 판정304b · home_contract §8] 남는 두 문구의 현행 원문 — task 0 = `지금 처리할 일이 없어요`,
      //   향후 인력 실패 = 다가오는 근무 칸 `다가오는 근무를 불러오지 못했어요`(해요체 · 뜻 같음).
      expect(code.contains("'지금 처리할 일이 없어요'"), true);
      expect(code.contains("'다가오는 근무를 불러오지 못했어요'"), true);
      expect(code.contains("'향후 7일 인원이 모두 충원됐어요'"), false);
    });

    test('05-d 당일 명단 CTA가 Today header에 들어왔다 (08D.3)', () {
      // [HOME-V2-08D.3] 08D.1/08D.2에서 "아직 없다"로 고정하던 자리.
      //   generic 문구가 아닌 canonical 이름으로 들어왔는지까지 같이 본다.
      final ops = _codeOf(_bodyOf(home, 'Widget _buildTodayOps('));
      // [F1 · 판정304b] 오늘의 근무 일반 탐색 버튼 두 개의 canonical 이름 — `업무별 현황` · `근무자 명단`(옛 `당일 명단`).
      expect(ops.contains("('업무별 현황', "), true);
      expect(ops.contains("('근무자 명단', "), true);
      expect(ops.contains("'당일 명단'"), false);
      expect(ops.contains("'상세보기'"), false);
      expect(ops.contains("'전체보기'"), false);
    });

    test('05-e Today는 KPI가 아니라 operational group이다', () {
      // [HOME-V2-08D.3] 3-column KPI는 폐기됐다. 08D.1이 지키려던 것은
      //   "shell Phase에서 Today를 재구성하지 않는다"였고, 재구성은 이제 08D.3의 범위다.
      expect(code.contains('Widget _opsMetric('), false);
      expect(code.contains('Widget _opsMetricDivider('), false);
      final st = _codeOf(_bodyOf(home, 'Widget? _buildTodayStaffingSummary('));
      expect(st.contains(r"$required명 중 $confirmed명 확정"), true);
      final issues = _codeOf(_bodyOf(home, 'List<Widget> _buildTodayIssueRows('));
      expect(issues.contains('_todayIssueRow(s,'), true);
    }, skip: '[U304b] 판정304b(2026-12-01)로 대체된 HOME-V2 설계 고정 — 오늘 카드·Hero·다가오는 행 구조가 바뀜. 새 계약 시험: test/u304b_admin_home_board_widget_test.dart · test/u304b_home_board_model_test.dart (U304b_impl_1 §시험 표)');

    test('05-f upcoming interaction 무변경', () {
      final f = _codeOf(_bodyOf(home, 'Widget _buildFutureShortageRow('));
      expect(f.contains('_navigateToDayApplicantsForDate(context, day)'), true);
      expect(f.contains('Icons.chevron_right'), true);
    }, skip: '[U304b] 판정304b(2026-12-01)로 대체된 HOME-V2 설계 고정 — 오늘 카드·Hero·다가오는 행 구조가 바뀜. 새 계약 시험: test/u304b_admin_home_board_widget_test.dart · test/u304b_home_board_model_test.dart (U304b_impl_1 §시험 표)');
  });

  // ══════════════════════════════════════════════════════════════
  // §21 §22 §23 — correctness 무회귀
  // ══════════════════════════════════════════════════════════════
  group('06. 무회귀', () {
    test('06-a task truth가 posting lifecycle과 분리돼 있다 (§21)', () {
      final dash = _codeOf(_bodyOf(home, 'Widget _buildActionDashboard('));
      expect(dash.contains('publishedPostingCount'), false);
      expect(dash.contains('hasDraftPosting'), false);
      expect(dash.contains('_makeActionRows(context, s, up, cs)'), true);
      // 9종 row 전부 살아 있다
      for (final label in [
        "label: '퇴사 요청'", "label: '지원 검토'", "label: '일정 변경 요청'", // [F1 · DU 문구 감사 2026-11-11] 제목만 바뀜
        "label: '계약 미발송'", "label: '마감 필요'", "label: '중간정산 요청'",
        "label: '급여 변경 요청'", "label: '이체 대기'", "label: '계약 확인 필요'",
      ]) {
        expect(home.contains(label), true, reason: label);
      }
    });

    test('06-b navigation / destination 무변경 (§22)', () {
      expect(home.contains('_navigateToDayApplicantsForDate(context, day)'),
          true);
      expect(home.contains('_openTodayAttendanceDialog(context)'), true);
      expect('_safeNavigate('.allMatches(code).length >= 8, true);
      expect(code.contains('_requireApprovedBusiness('), true);
    }, skip: '[U304b] 판정304b(2026-12-01)로 대체된 HOME-V2 설계 고정 — 오늘 카드·Hero·다가오는 행 구조가 바뀜. 새 계약 시험: test/u304b_admin_home_board_widget_test.dart · test/u304b_home_board_model_test.dart (U304b_impl_1 §시험 표)');

    test('06-c mutation freshness 무변경 (§22)', () {
      final att = _flat(
          _codeOf(_bodyOf(home, 'Future<void> _openTodayAttendanceDialog(')));
      expect(att.contains('unawaited(_loadTodayAttendance());'), true);
      expect(att.contains('unawaited(_loadStaffingReadiness());'), true);
      // [HOME-V2-08D.2] +1 — Hero의 `공고 등록` 성공도 staffing을 바꾼다.
      expect('notifyDataChanged'.allMatches(code).length, 4);
      final create = _flat(_codeOf(_bodyOf(home, 'void _openCreatePosting(')));
      expect(create.contains('WorkforceController.notifyDataChanged( origin: AdminMutationOrigin.home, )'),
          true);
    }, skip: '[U304b] 판정304b(2026-12-01)로 대체된 HOME-V2 설계 고정 — 오늘 카드·Hero·다가오는 행 구조가 바뀜. 새 계약 시험: test/u304b_admin_home_board_widget_test.dart · test/u304b_home_board_model_test.dart (U304b_impl_1 §시험 표)');

    test('06-d self-origin skip 무변경 (§22)', () {
      final onMut = _flat(_codeOf(_bodyOf(home, 'void _onAdminMutation(')));
      expect(
        onMut.contains(
            'if (WorkforceController.lastMutationOrigin == AdminMutationOrigin.home) { return; }'),
        true,
      );
    });

    test('06-e ERROR ≠ ZERO · partial 무변경 (§22)', () {
      expect(code.contains('_todayOpsErrorRow('), true);
      expect(code.contains('_partialStaffingNotice('), true);
      expect(code.contains('hasUsableData'), true);
      expect(code.contains('hasTodayTarget'), true);
    }, skip: '[U304b] 판정304b(2026-12-01)로 대체된 HOME-V2 설계 고정 — 오늘 카드·Hero·다가오는 행 구조가 바뀜. 새 계약 시험: test/u304b_admin_home_board_widget_test.dart · test/u304b_home_board_model_test.dart (U304b_impl_1 §시험 표)');

    test('06-f loader 수 · API 호출 불변 (§23)', () {
      expect(
        RegExp(r'Future<void> _load\w+\(').allMatches(code).length,
        5,
        reason: 'canonicalSummary · staffingReadiness · todayAttendance · '
            'readiness · approvedBusinessStatus',
      );
      final refresh = _codeOf(_bodyOf(home, 'Future<void> _refresh('));
      for (final l in [
        '_loadCanonicalSummary()',
        '_loadStaffingReadiness()',
        '_loadTodayAttendance()',
      ]) {
        expect(refresh.contains(l), true, reason: l);
      }
    }, skip: '[U304b] 판정304b(2026-12-01)로 대체된 HOME-V2 설계 고정 — 오늘 카드·Hero·다가오는 행 구조가 바뀜. 새 계약 시험: test/u304b_admin_home_board_widget_test.dart · test/u304b_home_board_model_test.dart (U304b_impl_1 §시험 표)');

    test('06-g listener 무변경 (§23)', () {
      expect(code.contains('WorkforceController.dataRevision.addListener(_onAdminMutation)'),
          true);
      expect(code.contains('WorkforceController.dataRevision.removeListener(_onAdminMutation)'),
          true);
    });

    test('06-h 새 카드 컴포넌트를 만들지 않았다', () {
      for (final t in ['class HomeCard', 'class AdminSurface', 'class HeroCard']) {
        expect(home.contains(t), false, reason: t);
      }
    });
  });

  // ══════════════════════════════════════════════════════════════
  // §18 — 08D.2 준비 상태 READ (state 추가 없음)
  // ══════════════════════════════════════════════════════════════
  group('07. 로스터 파생 state — 추가 read 0', () {
    final loader = _codeOf(_bodyOf(home, 'Future<void> _loadTodayAttendance('));

    test('07-a 이미 읽은 로스터에서만 파생한다', () {
      expect(loader.contains('_reads.confirmedWorkers('), true);
      expect(home.contains('svc.getConfirmedWorkersByDateAndBusinessOrThrow('), true);
      // 조회는 기존 두 개뿐 — 새 쿼리를 넣지 않았다
      expect('await _firestoreService.'.allMatches(loader).length, 0);
      expect('_reads.attendanceByDate('.allMatches(loader).length, 1);
      expect(
        '_reads.confirmedWorkers('
            .allMatches(loader)
            .length,
        1,
      );
    });

    test('07-b 세 파생값을 보존한다', () {
      expect(loader.contains('_hasTodayRoster      = allConfirmed.isNotEmpty;'),
          true);
      expect(loader.contains('_todayFirstStart     = firstStart;'), true);
      expect(loader.contains('_todayWorkSummary    = _summarizeWork('), true);
    }, skip: '[U304b] 판정304b(2026-12-01)로 대체된 HOME-V2 설계 고정 — 오늘 카드·Hero·다가오는 행 구조가 바뀜. 새 계약 시험: test/u304b_admin_home_board_widget_test.dart · test/u304b_home_board_model_test.dart (U304b_impl_1 §시험 표)');

    test('07-c 실패 시 파생값도 null — ERROR ≠ ZERO', () {
      final catchAt = loader.lastIndexOf('} catch (e) {');
      final body = loader.substring(catchAt);
      expect(body.contains('_hasTodayRoster      = null;'), true);
      expect(body.contains('_todayFirstStart     = null;'), true);
      expect(body.contains('_todayWorkSummary    = null;'), true);
    }, skip: '[U304b] 판정304b(2026-12-01)로 대체된 HOME-V2 설계 고정 — 오늘 카드·Hero·다가오는 행 구조가 바뀜. 새 계약 시험: test/u304b_admin_home_board_widget_test.dart · test/u304b_home_board_model_test.dart (U304b_impl_1 §시험 표)');

    test('07-d 요약은 대표값을 지어내지 않는다', () {
      final sum = _codeOf(_bodyOf(home, 'static String? _summarizeWork('));
      expect(sum.contains("'업무 \${workTypes.length}개'"), true);
      expect(sum.contains("'시간대 \${ranges.length}개'"), true);
      expect(sum.contains("외 \${bizNames.length - 1}곳"), true);
      expect(sum.contains('return parts.isEmpty ? null : parts.join'), true);
    }, skip: '[U304b] 판정304b(2026-12-01)로 대체된 HOME-V2 설계 고정 — 오늘 카드·Hero·다가오는 행 구조가 바뀜. 새 계약 시험: test/u304b_admin_home_board_widget_test.dart · test/u304b_home_board_model_test.dart (U304b_impl_1 §시험 표)');
  });
}
