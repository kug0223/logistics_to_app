import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import '../../time/time.dart';
import '../../presentation/money_format.dart';
import '../../utils/settled_pay_sum.dart';

/// [LABOR1 · 대표 12-08] 서버 요약의 세전 합 — 숫자로 있을 때만. 없으면(옛 문서) null = '세전 확인 필요'(0 아님).
int? _grossOrNull(Object? v) => v is num && v.isFinite ? v.toInt() : null;
int _countOrZero(Object? v) => v is num && v.isFinite ? v.toInt() : 0;

class PayrollWorkerSummary {
  final String workerId;
  final String name;
  final int totalPayout;
  final int workDays;
  /// [LABOR1] 세전 합(서버 totalGross). null = 옛 문서라 모름.
  final int? totalGross;
  /// [LABOR1] 세전 모름 건수(서버 grossMissingCount).
  final int grossMissingCount;

  const PayrollWorkerSummary({
    required this.workerId,
    required this.name,
    required this.totalPayout,
    required this.workDays,
    this.totalGross,
    this.grossMissingCount = 0,
  });

  /// [LABOR1] 이 사람 이 달 세전·실수령 — 공용 SettledPaySum 문구로 보인다.
  SettledPaySum get pay => SettledPaySum.fromSummary(
      count: workDays, netTotal: totalPayout, grossTotal: totalGross, grossMissing: grossMissingCount);

  factory PayrollWorkerSummary.fromMap(String workerId, Map<String, dynamic> map) {
    return PayrollWorkerSummary(
      workerId: workerId,
      name: map['name'] as String? ?? '',
      totalPayout: (map['totalPayout'] as num?)?.toInt() ?? 0,
      workDays: (map['workDays'] as num?)?.toInt() ?? 0,
      totalGross: _grossOrNull(map['totalGross']),
      grossMissingCount: _countOrZero(map['grossMissingCount']),
    );
  }

  static PayrollWorkerSummary? tryFromMap(String workerId, Map<String, dynamic> map) {
    try {
      return PayrollWorkerSummary.fromMap(workerId, map);
    } catch (e) {
      debugPrint('[PayrollWorkerSummary] tryFromMap 파싱 실패 workerId=$workerId: $e');
      return null;
    }
  }

  Map<String, dynamic> toMap() => {
    'name': name,
    'totalPayout': totalPayout,
    'workDays': workDays,
    if (totalGross != null) 'totalGross': totalGross,
    'grossMissingCount': grossMissingCount,
  };
}

class PayrollSummaryModel {

  final String id; // {businessId}_{YYYY-MM}
  final String businessId;
  final String yearMonth; // 'YYYY-MM'
  final int year;
  final int month;
  final int totalPayout;
  final int confirmedCount;
  final int workerCount;
  final int pendingCount;         // 미확정 (wagePending/wageCalculated)
  final int notTransferredCount;  // 미이체 (wageConfirmed)
  final Map<String, PayrollWorkerSummary> workers;
  final DateTime updatedAt;
  /// [LABOR1 · 대표 12-08] 세전 합(서버 payroll_summaries.totalGross · 알려진 것만). null = 옛 문서라 모름.
  final int? totalGross;
  /// [LABOR1] 세전 모름 건수(서버 grossMissingCount).
  final int grossMissingCount;

  const PayrollSummaryModel({
    required this.id,
    required this.businessId,
    required this.yearMonth,
    required this.year,
    required this.month,
    required this.totalPayout,
    required this.confirmedCount,
    required this.workerCount,
    this.pendingCount = 0,
    this.notTransferredCount = 0,
    required this.workers,
    required this.updatedAt,
    this.totalGross,
    this.grossMissingCount = 0,
  });

  factory PayrollSummaryModel.fromMap(Map<String, dynamic> data, String id) {
    // updatedAt: Firestore native Timestamp 또는 CF 응답의 {_seconds, _nanoseconds} 맵 둘 다 처리
    final rawTs = data['updatedAt'];
    final updatedAt = rawTs is Timestamp
        ? rawTs.toDate()
        : rawTs is Map
            ? DateTime.fromMillisecondsSinceEpoch(
                ((rawTs['_seconds'] as num?)?.toInt() ?? 0) * 1000 +
                    ((rawTs['_nanoseconds'] as num?)?.toInt() ?? 0) ~/ 1000000,
              )
            : AppClock.now();
    final workersRaw = Map<String, dynamic>.from((data['workers'] as Map?) ?? {});
    // [SAFETY] Firestore 내부 타입(_JsonMap)은 직접 as Map<String, dynamic> 캐스팅 실패 가능 — from()으로 안전 변환
    final workers = Map.fromEntries(
      workersRaw.entries.map((e) {
        // [LOW-FIX] e.value가 Map이 아닌 원시값이면 as Map 캐스트 전에 TypeError 발생 → is 체크로 방어
        if (e.value is! Map) return null;
        final s = PayrollWorkerSummary.tryFromMap(e.key, Map<String, dynamic>.from(e.value as Map));
        return s != null ? MapEntry(e.key, s) : null;
      }).whereType<MapEntry<String, PayrollWorkerSummary>>(),
    );
    return PayrollSummaryModel(
      id: id,
      businessId: data['businessId'] as String? ?? '',
      yearMonth: data['yearMonth'] as String? ?? '',
      year: (data['year'] as num?)?.toInt() ?? 0,
      month: (data['month'] as num?)?.toInt() ?? 0,
      totalPayout: (data['totalPayout'] as num?)?.toInt() ?? 0,
      confirmedCount: (data['confirmedCount'] as num?)?.toInt() ?? 0,
      workerCount: (data['workerCount'] as num?)?.toInt() ?? 0,
      pendingCount: (data['pendingCount'] as num?)?.toInt() ?? 0,
      notTransferredCount: (data['notTransferredCount'] as num?)?.toInt() ?? 0,
      workers: workers,
      updatedAt: updatedAt,
      totalGross: _grossOrNull(data['totalGross']),
      grossMissingCount: _countOrZero(data['grossMissingCount']),
    );
  }

  factory PayrollSummaryModel.fromFirestore(DocumentSnapshot doc) {
    final raw = doc.data();
    if (raw == null) {
      throw ArgumentError('PayrollSummaryModel: document ${doc.id} has no data');
    }
    return PayrollSummaryModel.fromMap(raw as Map<String, dynamic>, doc.id);
  }

  // 역직렬화 실패 격리 — workers 맵 손상 시 급여 조회 화면 전체 크래시 방지
  static PayrollSummaryModel? tryFromFirestore(DocumentSnapshot doc) {
    try {
      return PayrollSummaryModel.fromFirestore(doc);
    } catch (e, st) {
      debugPrint('[PayrollSummaryModel] 역직렬화 실패 id=${doc.id}: $e\n$st');
      return null;
    }
  }

  // CF onCall 응답용 — {_seconds, _nanoseconds}로 복원된 Timestamp 맵에서 파싱
  static PayrollSummaryModel? tryFromMap(Map<String, dynamic> data, String id) {
    try {
      return PayrollSummaryModel.fromMap(data, id);
    } catch (e, st) {
      debugPrint('[PayrollSummaryModel] 역직렬화 실패 id=$id: $e\n$st');
      return null;
    }
  }

  /// 빈 요약 (해당 월 데이터 없음)
  factory PayrollSummaryModel.empty({
    required String businessId,
    required int year,
    required int month,
  }) {
    final mm = month.toString().padLeft(2, '0');
    return PayrollSummaryModel(
      id: '${businessId}_$year-$mm',
      businessId: businessId,
      yearMonth: '$year-$mm',
      year: year,
      month: month,
      totalPayout: 0,
      confirmedCount: 0,
      workerCount: 0,
      workers: {},
      updatedAt: AppClock.now(),
      totalGross: 0,
    );
  }

  bool get isEmpty => confirmedCount == 0 && pendingCount == 0 && notTransferredCount == 0;

  String get formattedTotalPayout {
    if (totalPayout == 0) return '-';
    return Money.won(totalPayout);
  }

  /// [LABOR1] 이 달 세전·실수령 — 공용 SettledPaySum(확정 건수 = confirmedCount · 노쇼/결근 0원 제외 서버 식).
  SettledPaySum get pay => SettledPaySum.fromSummary(
      count: confirmedCount, netTotal: totalPayout, grossTotal: totalGross, grossMissing: grossMissingCount);

  List<PayrollWorkerSummary> get sortedWorkers =>
      workers.values.toList()..sort((a, b) => b.totalPayout.compareTo(a.totalPayout));
}
