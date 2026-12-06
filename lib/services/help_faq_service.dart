// lib/services/help_faq_service.dart
//
// help_faqs 컬렉션 CRUD 서비스 (슈퍼관리자 전용 write)

import 'package:cloud_firestore/cloud_firestore.dart';
import '../models/core/help_faq_model.dart';

/// [.65] 도움말 화면이 읽은 결과.
///   configured = 이 역할의 FAQ 문서가 하나라도 있다(비활성 포함).
///   문서가 아예 없을 때만 앱 내장 FAQ 를 쓴다 — 모두 비활성화한 상태를 내장 FAQ 로 되살리지 않는다.
class HelpFaqLoad {
  const HelpFaqLoad(this.items, {required this.configured});
  final List<HelpFaqModel> items;
  final bool configured;
}

/// [.65] 편집 창을 연 뒤 다른 관리자가 같은 항목의 내용을 바꿨다.
class HelpFaqChangedException implements Exception {}

/// [.65] 편집하려는 항목이 이미 삭제됐다.
class HelpFaqGoneException implements Exception {}

class HelpFaqService {
  // [.65] 지연 접근 — 시험에서 Firestore 없이 화면을 만들 수 있게.
  CollectionReference<Map<String, dynamic>> get _col =>
      FirebaseFirestore.instance.collection('help_faqs');

  /// 도움말 화면용. **읽기 실패는 던진다**.
  ///
  /// [.65] 실패를 빈 목록으로 돌려줘 화면이 앱 내장 FAQ 를 현재 내용처럼 보였다
  ///   (기기: 로그인 없이 읽기 거절 → 서버에 없는 내장 질문 표시).
  Future<HelpFaqLoad> loadForReader(String role) async {
    final snap = await _col
        .where('role', isEqualTo: role)
        .where('isActive', isEqualTo: true)
        .orderBy('order')
        .get();
    final items = snap.docs
        .map((d) => HelpFaqModel.tryFromMap(d.data(), d.id))
        .whereType<HelpFaqModel>()
        .toList();
    if (items.isNotEmpty) return HelpFaqLoad(items, configured: true);
    final any = await _col.where('role', isEqualTo: role).limit(1).get();
    return HelpFaqLoad(const [], configured: any.docs.isNotEmpty);
  }

  // 슈퍼관리자용 — 비활성 항목 포함 전체 목록
  Future<List<HelpFaqModel>> getAllItems(String role) async {
    final snap = await _col
        .where('role', isEqualTo: role)
        .orderBy('order')
        .get();
    return snap.docs
        .map((d) => HelpFaqModel.tryFromMap(d.data(), d.id))
        .whereType<HelpFaqModel>()
        .toList();
  }

  Future<String> addItem(HelpFaqModel item) async {
    final ref = await _col.add(item.toMap());
    return ref.id;
  }

  /// [.65] 내용(분류·질문·답변·헤더 여부)만 바꾼다 — 열었을 때의 내용([expected])과 지금이 같을 때만.
  ///   이전에는 열 때 받아 둔 항목 전체(order·isActive 포함)를 다시 써서, 그 사이 다른 관리자가
  ///   바꾼 답변·활성 상태를 조용히 되돌렸다(기기 반례). 순서·활성은 각자의 동작이 쓴다.
  Future<void> updateContent(HelpFaqModel edited,
      {required HelpFaqModel expected}) async {
    final ref = _col.doc(edited.id);
    await FirebaseFirestore.instance.runTransaction((tx) async {
      final snap = await tx.get(ref);
      final data = snap.data();
      if (!snap.exists || data == null) throw HelpFaqGoneException();
      final cur = HelpFaqModel.fromMap(data, snap.id);
      if (cur.category != expected.category ||
          cur.question != expected.question ||
          cur.answer != expected.answer ||
          cur.isHeader != expected.isHeader) {
        throw HelpFaqChangedException();
      }
      tx.update(ref, {
        'category': edited.category,
        'question': edited.question,
        'answer': edited.answer,
        'isHeader': edited.isHeader,
      });
    });
  }

  /// [.65] 활성 여부 하나만 쓴다(내용을 함께 쓰지 않는다). 없는 항목이면 실패한다.
  Future<void> setActive(String id, bool isActive) async {
    await _col.doc(id).update({'isActive': isActive});
  }

  Future<void> deleteItem(String id) async {
    await _col.doc(id).delete();
  }

  // order 필드 일괄 갱신 (드래그 리오더 후 호출)
  Future<void> reorderItems(List<HelpFaqModel> items) async {
    final batch = FirebaseFirestore.instance.batch();
    for (int i = 0; i < items.length; i++) {
      batch.update(_col.doc(items[i].id), {'order': i});
    }
    await batch.commit();
  }

  // 기본 FAQ 시드 — 기존 데이터 전체 삭제 후 재등록
  Future<void> seedDefaults() async {
    final batch = FirebaseFirestore.instance.batch();

    // 기존 삭제
    final existing = await _col.get();
    for (final d in existing.docs) {
      batch.delete(d.reference);
    }

    // 기본값 등록
    final defaults = [..._defaultUserFaqs, ..._defaultAdminFaqs];
    for (int i = 0; i < defaults.length; i++) {
      batch.set(_col.doc(), defaults[i].toMap());
    }

    await batch.commit();
  }

  // ──────────────────────────────────────────────
  // 기본 FAQ 데이터 (help_screen.dart 하드코딩과 동기화)
  // ──────────────────────────────────────────────

  static final _defaultUserFaqs = [
    _faq('user', 0, '📋 공고 & 지원', '', isHeader: true),
    _faq('user', 1, '📋 공고 & 지원', '공고에 어떻게 지원하나요?',
        answer: '하단 "일자리" 탭에서 날짜·지역별로 공고를 탐색할 수 있습니다. '
            '원하는 공고를 선택한 뒤 "지원하기" 버튼을 누르면 됩니다. '
            '관리자가 확정하면 알림과 함께 근로계약서 서명 요청이 전송됩니다.'),
    _faq('user', 2, '📋 공고 & 지원', '지원 취소는 어떻게 하나요?',
        answer: '대기 중인 지원은 "일자리" 탭 → "내 지원"에서 "취소"를 누르고 확인하면 바로 취소돼요.\n'
            '확정된 근무를 시작 5분 전부터 취소하면 노쇼 1회로 기록돼요.\n'
            '출근하지 않은 근무도 노쇼로 기록될 수 있어요.\n'
            '최근 90일 동안 노쇼 기록이 3회 이상이 되면 24시간 동안 새 지원·초대 수락 같은 새 근무를 잡을 수 없어요(로그인과 이미 확정된 근무의 출근·퇴근은 그대로 돼요).'),
    _faq('user', 3, '📋 공고 & 지원', '근무 확정·취소 알림이 오지 않아요.',
        answer: '① "내 정보" 탭 → "설정" → 알림에서 푸시 알림이 켜져 있는지 확인하세요.\n'
            '② 기기 설정에서 ALfit 알림 권한이 "허용"인지 확인하세요.\n'
            '③ "내 정보" 탭 → "설정" → 알림 세부 설정에서 "지원 현황 알림"이 활성화되어 있는지 확인하세요.'),
    _faq('user', 4, '⏰ 출퇴근 체크', '', isHeader: true),
    _faq('user', 5, '⏰ 출퇴근 체크', '출근 체크가 안 돼요.',
        answer: '① 근무지 근처(GPS 반경 내)에 있는지 확인하세요.\n'
            '② 위치 권한이 "항상 허용"으로 설정됐는지 확인하세요.\n'
            '③ 블루투스가 켜져 있는지 확인하세요 (비콘 방식 사업장).\n'
            '④ 근무일 당일이면 시작 시간 전에도 출근 체크할 수 있어요(일찍 온 시간은 사업장 기준대로 인정).\n'
            '그래도 안 되면 관리자에게 수동 시간 조정을 요청하세요.'),
    _faq('user', 6, '⏰ 출퇴근 체크', '실수로 출근 체크 시간이 잘못됐어요.',
        answer: '체크한 시간이 잘못됐다면 사업장 관리자에게 알려 주세요.\n'
            '관리자가 시간을 고칠 수 있고, 처음 체크한 시간은 따로 남아요.'),
    _faq('user', 7, '⏰ 출퇴근 체크', '퇴근 체크는 언제부터 가능한가요?',
        answer: '예정 퇴근 시간 이후부터 퇴근 체크가 가능합니다. '
            '연장 근무 시 실제 퇴근 시간을 기록하면 추가 근무가 반영됩니다.'),
    _faq('user', 8, '✍️ 근로계약서', '', isHeader: true),
    _faq('user', 9, '✍️ 근로계약서', '계약서 서명 요청이 왔어요. 어떻게 하나요?',
        answer: '화면 하단에 나타나는 계약서 서명 안내 배너를 탭하거나, '
            '"내 일정" → 해당 근무 카드 → "계약서 확인"을 눌러 내용을 확인한 뒤 서명하세요.\n'
            '계약서 화면에서 바로 서명을 그릴 수 있습니다. '
            '"내 정보" 탭 → 근무 관리 → "내 서명"에 미리 등록해두면 다음 계약서부터 편리하게 사용할 수 있습니다.\n'
            '서명 후 관리자와 본인 모두 서명된 계약서를 PDF로 확인할 수 있습니다.'),
    _faq('user', 10, '✍️ 근로계약서', '내 서명은 어디서 등록하나요?',
        answer: '"내 정보" 탭 → 근무 관리 → "내 서명"에서 서명 패드에 직접 서명을 그릴 수 있습니다. '
            '미리 등록해두면 계약서 서명 시 저장된 서명을 바로 사용할 수 있어 편리합니다. '
            '등록하지 않아도 계약서 화면에서 직접 서명할 수 있습니다. '
            '"변경"으로 언제든지 업데이트할 수 있습니다.'),
    _faq('user', 11, '💰 급여 & 임금명세서', '', isHeader: true),
    _faq('user', 12, '💰 급여 & 임금명세서', '임금명세서는 어디서 확인하나요?',
        answer: '"내 일정" 탭에서 근무 카드의 명세서 아이콘을 누른 뒤 "임금명세서 보기"를 누르면 '
            'PDF로 확인하고 인쇄·공유할 수 있어요.\n'
            '명세서 아이콘은 관리자가 급여를 확정한 뒤에 보여요.'),
    _faq('user', 13, '💰 급여 & 임금명세서', '급여가 예상과 다르게 계산됐어요.',
        answer: '임금명세서에서 공제 내역(4대보험, 식대공제 등)을 확인하세요. '
            '야간 식대나 특정 공제가 적용됐을 수 있습니다. '
            '이상이 있으면 관리자에게 직접 문의하세요.'),
    _faq('user', 14, '📛 노쇼 & 이용 제한', '', isHeader: true),
    _faq('user', 15, '📛 노쇼 & 이용 제한', '노쇼 기록은 언제 남나요?',
        answer: '확정된 근무를 시작 5분 전부터 취소하면 노쇼 1회로 기록돼요.\n'
            '출근하지 않은 근무도 노쇼로 기록될 수 있어요.\n'
            '최근 90일 동안 노쇼 기록이 3회 이상이 되면 24시간 동안 새 지원·초대 수락 같은 새 근무를 잡을 수 없어요(로그인과 이미 확정된 근무의 출근·퇴근은 그대로 돼요).\n'
            '24시간이 지나면 제한이 자동으로 풀려요.'),
    _faq('user', 16, '📛 노쇼 & 이용 제한', '지원이 막혔어요. 어떻게 하나요?',
        answer: '최근 90일 동안 노쇼 기록이 3회 이상이 되면 24시간 동안 새 지원·초대 수락 같은 새 근무를 잡을 수 없어요(로그인과 이미 확정된 근무의 출근·퇴근은 그대로 돼요).\n'
            '24시간이 지나면 제한이 자동으로 풀리니 기다려 주세요.'),
    _faq('user', 17, '👤 계정 & 서류', '', isHeader: true),
    _faq('user', 18, '👤 계정 & 서류', '본인인증은 언제 하나요?',
        answer: '회원가입 시 휴대폰 본인인증(KG이니시스)을 완료하면 가입이 완료됩니다. '
            '별도로 인증을 다시 할 필요가 없습니다.'),
    _faq('user', 19, '👤 계정 & 서류', '서류(신분증, 통장사본 등)는 어디서 등록하나요?',
        answer: '"내 정보" 탭 → 근무 관리 → "내 서류 관리"에서 신분증, 계좌정보, 통장사본을 등록할 수 있습니다. '
            '서류 미등록 시 일부 사업장에서 지원이 제한될 수 있습니다.'),
  ];

  static final _defaultAdminFaqs = [
    _faq('admin', 0, '📢 공고(TO) 등록 & 관리', '', isHeader: true),
    _faq('admin', 1, '📢 공고(TO) 등록 & 관리', '공고는 어떻게 등록하나요?',
        answer: '홈 화면 우측 상단 "+" 버튼 → 필요 정보(업종, 날짜, 시간, 인원, 시급)를 입력 → '
            '"공개"를 누르면 즉시 지원자를 받을 수 있습니다. '
            '"임시저장" 후 나중에 공개하는 것도 가능합니다.'),
    _faq('admin', 2, '📢 공고(TO) 등록 & 관리', '지원자를 어떻게 확정하나요?',
        answer: '홈 달력 → 해당 날짜 탭 → 공고 카드 → "지원자 목록"에서 '
            '원하는 지원자의 "확정" 버튼을 누르세요. '
            '확정 후 근로계약서를 발송하려면 날인 후 "계약서 발송"을 눌러주세요.'),
    _faq('admin', 3, '📢 공고(TO) 등록 & 관리', '등록된 공고를 수정하거나 삭제할 수 있나요?',
        answer: '홈 달력 → 해당 공고 카드 → "수정" 또는 "삭제"를 선택하세요. '
            '이미 확정된 지원자가 있으면 날짜·시간 수정이 제한되며, '
            '삭제 시 확정된 지원자에게 취소 알림이 전송됩니다.'),
    _faq('admin', 4, '📋 근로계약서', '', isHeader: true),
    _faq('admin', 5, '📋 근로계약서', '계약서는 어떻게 발송하나요?',
        answer: '지원자 확정 후, 지원자 카드에서 "계약서 발송" 버튼을 누르세요. '
            '사전에 날인(인감/서명)이 등록되어 있어야 합니다. '
            '발송된 계약서는 근무자 앱에서 서명 요청이 표시됩니다.'),
    _faq('admin', 6, '📋 근로계약서', '계약서 템플릿은 어디서 관리하나요?',
        answer: '"관리" 탭 → 계약 → "계약서 템플릿"에서 템플릿을 추가·수정·삭제할 수 있습니다. '
            '업무 유형별로 다른 템플릿을 설정하면 공고 등록 시 자동으로 적용됩니다.'),
    _faq('admin', 7, '📋 근로계약서', '근무자가 계약서 서명을 아직 안 했어요.',
        answer: '해당 지원자 카드에서 서명 대기 상태를 볼 수 있습니다. '
            '근무자에게 직접 안내하거나, 알림이 자동 발송됩니다.'),
    _faq('admin', 8, '📅 당일 출퇴근 관리', '', isHeader: true),
    _faq('admin', 9, '📅 당일 출퇴근 관리', '당일 근무 현황은 어디서 보나요?',
        answer: '홈 달력 → 해당 날짜 → 공고 카드 → "당일명단" 버튼을 누르세요. '
            '실시간 출퇴근 현황, 지각·노쇼 여부를 한눈에 확인할 수 있습니다.'),
    _faq('admin', 10, '📅 당일 출퇴근 관리', '근무자가 출퇴근 체크를 못 했을 때 어떻게 하나요?',
        answer: '당일명단 → 해당 근무자 → "시간 조정" 버튼으로 관리자가 직접 '
            '출퇴근 시간을 입력할 수 있습니다. '
            '원본 기록(근무자가 체크한 시간)은 별도 보관됩니다.'),
    _faq('admin', 11, '📅 당일 출퇴근 관리', '노쇼 처리는 어떻게 하나요?',
        answer: '당일명단 → 해당 근무자 → "노쇼 처리" 버튼을 누르세요. '
            '노쇼로 처리하면 그 근무자에게 노쇼 기록이 1회 남아요.\n'
            '최근 90일 동안 노쇼 기록이 3회 이상이 되면 그 근무자는 24시간 동안 새 지원·초대 수락 같은 새 근무를 잡을 수 없어요(로그인과 이미 확정된 근무의 출근·퇴근은 그대로 돼요).'),
    _faq('admin', 12, '💳 급여 관리', '', isHeader: true),
    _faq('admin', 13, '💳 급여 관리', '급여 확정은 어떻게 하나요?',
        answer: '홈 → "급여 관리" → 해당 월 선택 → 근무자별 "급여 확인"에서 '
            '공제 항목을 검토한 뒤 "급여 확정"을 누르세요. '
            '확정 후 근무자 앱에 임금명세서가 공개됩니다.'),
    _faq('admin', 14, '💳 급여 관리', '식대(야식) 공제는 어떻게 적용하나요?',
        answer: '급여 확인 화면의 그룹 헤더에서 공제 시간(+30분 / +60분 / +90분)을 선택하면 '
            '그룹 내 근무자에게 일괄 적용됩니다. '
            '개별 근무자별로 다르게 설정하는 것도 가능합니다.'),
    _faq('admin', 15, '💳 급여 관리', '급여 이체 내역을 엑셀로 내보낼 수 있나요?',
        answer: '"급여 지급 현황" 화면 → "엑셀" 버튼을 누르면 '
            '은행 일괄이체용 엑셀 파일이 생성됩니다. '
            '이름·은행명·계좌번호·이체금액이 포함됩니다.'),
    _faq('admin', 16, '👥 근무자 & 멤버 관리', '', isHeader: true),
    _faq('admin', 17, '👥 근무자 & 멤버 관리', '고정 근무자를 등록하려면?',
        answer: '장기 공고에서 지원자를 확정하면 고정 근무자 명단에 들어가요.\n'
            '명단은 "근무" 탭 위쪽, 날짜 옆에 있는 톱니 모양 "고정 근로자" 버튼을 누르면 볼 수 있어요.\n'
            '근무자 관리 권한이 있어야 "근무" 탭과 이 버튼이 보여요.'),
    _faq('admin', 18, '👥 근무자 & 멤버 관리', '서브관리자(하위 관리자)를 추가하려면?',
        answer: '"관리" 탭 → 사업장 관리 → "팀원 관리"에서 전화번호로 찾아 '
            '서브관리자로 초대하고 권한(공고 관리/근무자 관리/급여 관리/계약서 관리)을 '
            '개별 설정할 수 있습니다.'),
    _faq('admin', 19, '⚙️ 사업장 설정', '', isHeader: true),
    _faq('admin', 20, '⚙️ 사업장 설정', '업무 유형은 어디서 추가·관리하나요?',
        answer: '"관리" 탭 → 사업장 관리 → "업무 관리"에서 업종별 업무 유형을 추가하고 '
            '시급·일급 기준을 설정할 수 있습니다. '
            '공고 등록 시 이 업무 유형을 선택하면 임금이 자동으로 적용됩니다.'),
    _faq('admin', 21, '⚙️ 사업장 설정', '날인(인감/서명)은 어디서 등록하나요?',
        answer: '"관리" 탭 → 사업장 관리 → "인감/서명" 카드에서 도장 이미지 업로드 또는 '
            '직접 서명으로 날인을 등록할 수 있습니다. '
            '계약서 발송 시 자동으로 적용됩니다.'),
  ];

  static HelpFaqModel _faq(
    String role,
    int order,
    String category,
    String question, {
    String answer = '',
    bool isHeader = false,
  }) {
    return HelpFaqModel(
      id: '',
      role: role,
      order: order,
      category: category,
      question: isHeader ? category : question,
      answer: answer,
      isHeader: isHeader,
      isActive: true,
    );
  }
}
