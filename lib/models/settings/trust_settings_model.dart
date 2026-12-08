import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

/// 신뢰도 증감 규칙
class TrustRule {
  final String type;
  final int points;
  final String description;
  final double? condition;  // 예: 평점 4.5 이상

  TrustRule({
    required this.type,
    required this.points,
    required this.description,
    this.condition,
  });

  factory TrustRule.fromMap(Map<String, dynamic> map) {
    return TrustRule(
      type: map['type'] ?? '',
      points: (map['points'] as num?)?.toInt() ?? 0,
      description: map['description'] ?? '',
      condition: (map['condition'] as num?)?.toDouble(),
    );
  }

  static TrustRule? tryFromMap(Map<String, dynamic> map) {
    try {
      return TrustRule.fromMap(map);
    } catch (e) {
      debugPrint('[TrustRule] tryFromMap 파싱 실패: $e');
      return null;
    }
  }

  Map<String, dynamic> toMap() {
    return {
      'type': type,
      'points': points,
      'description': description,
      'condition': condition,
    };
  }
}

/// 재시작 프로그램 설정
class RestartProgramSettings {
  final int resetScore;
  final int noshowReduction;
  final int lateReduction;
  final int cooldownDays;

  RestartProgramSettings({
    this.resetScore = 50,
    this.noshowReduction = 1,
    this.lateReduction = 1,
    this.cooldownDays = 60,
  });

  factory RestartProgramSettings.fromMap(Map<String, dynamic> map) {
    return RestartProgramSettings(
      resetScore: (map['resetScore'] as num?)?.toInt() ?? 50,
      noshowReduction: (map['noshowReduction'] as num?)?.toInt() ?? 1,
      lateReduction: (map['lateReduction'] as num?)?.toInt() ?? 1,
      cooldownDays: (map['cooldownDays'] as num?)?.toInt() ?? 60,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'resetScore': resetScore,
      'noshowReduction': noshowReduction,
      'lateReduction': lateReduction,
      'cooldownDays': cooldownDays,
    };
  }
}

/// 신뢰도 설정 모델
/// Firestore: /settings/trust_rules
class TrustSettingsModel {
  final int startScore;
  final int maxScore;
  final List<TrustRule> increaseRules;
  final List<TrustRule> decreaseRules;
  final RestartProgramSettings restartProgram;

  TrustSettingsModel({
    this.startScore = 50,
    this.maxScore = 100,
    this.increaseRules = const [],
    this.decreaseRules = const [],
    RestartProgramSettings? restartProgram,
  }) : restartProgram = restartProgram ?? RestartProgramSettings();

  /// 기본 설정
  ///
  /// 노쇼 패널티는 TrustScoreHelper 공식(누진: 1회=-5, 2회=-8, 3회+=-10)과 일치시킨다.
  factory TrustSettingsModel.defaults() {
    return TrustSettingsModel(
      startScore: 60,
      maxScore: 100,
      increaseRules: [
        TrustRule(type: 'work_complete', points: 1, description: '근무 완료 (1일)'),
        TrustRule(type: 'good_review',   points: 2, description: '좋은 평가', condition: 4.5),
        TrustRule(type: 'rehire_yes',    points: 1, description: '재고용 희망'),
      ],
      decreaseRules: [
        TrustRule(type: 'late',          points: -1,  description: '지각 (1~2회)'),
        TrustRule(type: 'late_repeat',   points: -2,  description: '지각 (3~5회)'),
        TrustRule(type: 'late_chronic',  points: -3,  description: '지각 (6회+)'),
        TrustRule(type: 'noshow_1',      points: -5,  description: '노쇼 1회'),
        TrustRule(type: 'noshow_2',      points: -8,  description: '노쇼 2회 누진'),
        TrustRule(type: 'noshow_3plus',  points: -10, description: '노쇼 3회+ 누진'),
        TrustRule(type: 'bad_review',    points: -2,  description: '낮은 평가', condition: 2.0),
      ],
      restartProgram: RestartProgramSettings(),
    );
  }

  factory TrustSettingsModel.fromMap(Map<String, dynamic> map) {
    return TrustSettingsModel(
      startScore: (map['startScore'] as num?)?.toInt() ?? 60,
      maxScore: (map['maxScore'] as num?)?.toInt() ?? 100,
      increaseRules: (map['increaseRules'] as List<dynamic>?)
          ?.map((e) => TrustRule.tryFromMap(Map<String, dynamic>.from(e as Map)))
          .whereType<TrustRule>()
          .toList() ?? [],
      decreaseRules: (map['decreaseRules'] as List<dynamic>?)
          ?.map((e) => TrustRule.tryFromMap(Map<String, dynamic>.from(e as Map)))
          .whereType<TrustRule>()
          .toList() ?? [],
      restartProgram: map['restartProgram'] != null
          ? RestartProgramSettings.fromMap(map['restartProgram'])
          : RestartProgramSettings(),
    );
  }

  factory TrustSettingsModel.fromFirestore(DocumentSnapshot doc) {
    final raw = doc.data();
    if (raw == null) throw ArgumentError('TrustSettingsModel.fromFirestore: doc.data() is null (id: ${doc.id})');
    return TrustSettingsModel.fromMap(raw as Map<String, dynamic>);
  }

  Map<String, dynamic> toMap() {
    return {
      'startScore': startScore,
      'maxScore': maxScore,
      'increaseRules': increaseRules.map((r) => r.toMap()).toList(),
      'decreaseRules': decreaseRules.map((r) => r.toMap()).toList(),
      'restartProgram': restartProgram.toMap(),
    };
  }

  /// 노쇼 누적 횟수별 증분 감점 조회 (1회=-5, 2회=-8, 3회+=-10).
  ///
  /// TrustScoreHelper 공식의 누진 계산과 동일한 값을 반환한다.
  // 판정 대기 J42: 시험 전용(앱 호출 0)
  int getNoshowPenalty(int noshowCount) {
    switch (noshowCount) {
      case 1:
        return decreaseRules
            .firstWhere((r) => r.type == 'noshow_1',
                orElse: () => TrustRule(type: '', points: -5, description: ''))
            .points;
      case 2:
        return decreaseRules
            .firstWhere((r) => r.type == 'noshow_2',
                orElse: () => TrustRule(type: '', points: -8, description: ''))
            .points;
      default:
        return decreaseRules
            .firstWhere((r) => r.type == 'noshow_3plus',
                orElse: () => TrustRule(type: '', points: -10, description: ''))
            .points;
    }
  }
}

/// 리뷰 태그 설정 모델
/// Firestore: /settings/review_tags
class ReviewTagsModel {
  /// 지원자 긍정 태그 (관리자 → 지원자)
  final List<String> positiveTags;
  
  /// 지원자 개선 태그 (관리자 → 지원자)
  final List<String> improvementTags;
  
  /// 사업장 긍정 태그 (지원자 → 사업장)
  final List<String> businessPositiveTags;
  
  /// 사업장 개선 태그 (지원자 → 사업장)
  final List<String> businessImprovementTags;

  ReviewTagsModel({
    this.positiveTags = const [],
    this.improvementTags = const [],
    this.businessPositiveTags = const [],
    this.businessImprovementTags = const [],
  });

  /// 기본 태그
  factory ReviewTagsModel.defaults() {
    return ReviewTagsModel(
      positiveTags: [
        '시간 준수',
        '성실함',
        '작업 속도',
        '소통 원활',
        '꼼꼼함',
        '체력 좋음',
        '협조적',
        '빠른 습득',
      ],
      improvementTags: [
        '지각/조퇴',
        '무단 이탈',
        '작업 미숙',
        '소통 부족',
        '태도 불량',
        '집중력',
      ],
      businessPositiveTags: [
        '급여 정확',
        '친절한 관리자',
        '시설 청결',
        '업무 설명 명확',
        '휴게시간 준수',
        '교통 편리',
      ],
      businessImprovementTags: [
        '업무 과중',
        '소통 부족',
        '시설 불편',
        '대기 시간 김',
        '안전 문제',
      ],
    );
  }

  factory ReviewTagsModel.fromMap(Map<String, dynamic> map) {
    return ReviewTagsModel(
      positiveTags: List<String>.from(map['positiveTags'] ?? []),
      improvementTags: List<String>.from(map['improvementTags'] ?? []),
      businessPositiveTags: List<String>.from(map['businessPositiveTags'] ?? []),
      businessImprovementTags: List<String>.from(map['businessImprovementTags'] ?? []),
    );
  }

  factory ReviewTagsModel.fromFirestore(DocumentSnapshot doc) {
    final raw = doc.data();
    if (raw == null) throw ArgumentError('ReviewTagsModel.fromFirestore: doc.data() is null (id: ${doc.id})');
    return ReviewTagsModel.fromMap(raw as Map<String, dynamic>);
  }

  Map<String, dynamic> toMap() {
    return {
      'positiveTags': positiveTags,
      'improvementTags': improvementTags,
      'businessPositiveTags': businessPositiveTags,
      'businessImprovementTags': businessImprovementTags,
    };
  }
}
