part of 'foreign_id_ocr_service.dart';

// 외국인등록증 OCR — 결과 모델과 전체 글자 해석기(_parse 본문).
//   1,500줄 기준(정리 기준 3)으로 옮겼다. 동작 변경 0: 본문 그대로 · 서비스의 정적 멤버만 `ForeignIdOcrService.` 를 붙였다.

/// 외국인등록증 OCR 결과
class ForeignIdOcrResult {
  /// 성명 (외국인등록증 기재 공식 이름, 정규화된 ASCII)
  final String? legalName;

  /// 외국인등록번호 13자리 평문 (서버 전송용 — 화면 표시는 maskedForeignId 사용)
  final String? foreignIdRaw;

  /// 체류자격 (예: E-9, F-4, H-2)
  final String? visaType;

  /// 체류기간만료일 (ISO 8601: YYYY-MM-DD)
  final String? stayExpiryDate;

  final bool legalNameFailed;
  final bool foreignIdFailed;
  final bool visaTypeFailed;
  final bool stayExpiryFailed;

  // ── [Phase A.4] OCR quality tracking ─────────────────────────────────────

  /// Full-card Korean OCR에서 diacritic normalization이 발생했는지.
  final bool legalNameHadDiacritic;

  /// 성명 최종 선택 OCR source.
  /// - 'LATIN_REGION' : 2차 Latin region OCR 결과 (더 정확)
  /// - 'FULL_OCR'     : 1차 Korean OCR 정규화 결과 (fallback)
  /// - 'NONE'         : 인식 실패
  final String legalNameOcrSource;

  const ForeignIdOcrResult({
    this.legalName,
    this.foreignIdRaw,
    this.visaType,
    this.stayExpiryDate,
    this.legalNameFailed = false,
    this.foreignIdFailed = false,
    this.visaTypeFailed = false,
    this.stayExpiryFailed = false,
    this.legalNameHadDiacritic = false,
    this.legalNameOcrSource = 'NONE',
  });

  String? get maskedForeignId { // 판정 대기 J42: 시험 전용(앱 호출 0)
    if (foreignIdRaw == null || foreignIdRaw!.length < 7) return null;
    final front = foreignIdRaw!.substring(0, 6);
    final genderDigit = foreignIdRaw!.substring(6, 7);
    return '$front-$genderDigit******';
  }

  bool get isFullyRecognized => // 판정 대기 J42: 시험 전용(앱 호출 0)
      !legalNameFailed && !foreignIdFailed && !visaTypeFailed;

  bool get shouldPromptNameVerification =>
      legalNameHadDiacritic || legalNameOcrSource == 'FULL_OCR';

  ForeignIdOcrResult copyWith({
    String? legalName,
    String? foreignIdRaw,
    String? visaType,
    String? stayExpiryDate,
    bool? legalNameFailed,
    bool? foreignIdFailed,
    bool? visaTypeFailed,
    bool? stayExpiryFailed,
    bool? legalNameHadDiacritic,
    String? legalNameOcrSource,
  }) {
    return ForeignIdOcrResult(
      legalName: legalName ?? this.legalName,
      foreignIdRaw: foreignIdRaw ?? this.foreignIdRaw,
      visaType: visaType ?? this.visaType,
      stayExpiryDate: stayExpiryDate ?? this.stayExpiryDate,
      legalNameFailed: legalNameFailed ?? this.legalNameFailed,
      foreignIdFailed: foreignIdFailed ?? this.foreignIdFailed,
      visaTypeFailed: visaTypeFailed ?? this.visaTypeFailed,
      stayExpiryFailed: stayExpiryFailed ?? this.stayExpiryFailed,
      legalNameHadDiacritic:
          legalNameHadDiacritic ?? this.legalNameHadDiacritic,
      legalNameOcrSource: legalNameOcrSource ?? this.legalNameOcrSource,
    );
  }
}

// [Phase A.5] ForeignIdOcrService._parse 본문 — (result, rawName, rawNameLines)를 돌려준다.
(ForeignIdOcrResult, String, List<String>) _ocrParse(String rawText) {
  final text = rawText.trim();

  String? legalName;
  String? foreignIdRaw;
  String? visaType;
  String? stayExpiryDate;
  bool legalNameHadDiacritic = false;
  final rawNameLines = <String>[];

  var dbgNameSrc  = 'NONE';
  var dbgRegSrc   = 'NONE';
  var dbgRawName  = '';
  final dbgRejected = <Map<String, String>>[];

  // ── 외국인등록번호 ──
  // [Phase A.5] 유연한 구분자: [-–—\s]{0,3} (하이픈+공백 2자 허용)
  final idMatch = ForeignIdOcrService._foreignIdPattern.firstMatch(text);
  if (idMatch != null) {
    foreignIdRaw = '${idMatch.group(1)}${idMatch.group(2)}';
    if (kDebugMode) dbgRegSrc = 'PRIMARY';
  } else {
    final confusionMatch = ForeignIdOcrService._foreignIdPatternConfusion.firstMatch(text);
    if (confusionMatch != null) {
      final front = (confusionMatch.group(1) ?? '').replaceAll('O', '0');
      final back = (confusionMatch.group(2) ?? '')
          .replaceAll('O', '0').replaceAll('I', '1').replaceAll('l', '1');
      if (RegExp(r'^\d{6}$').hasMatch(front) &&
          RegExp(r'^[5-9]\d{6}$').hasMatch(back)) {
        foreignIdRaw = '$front$back';
        if (kDebugMode) dbgRegSrc = 'CONFUSION';
      }
    }
  }

  // [A.10] Context-aware registration extraction:
  // 앞부분 6자리 내부에 공백이 있는 OCR 변형 처리 (예: "941 205-6760126").
  // 등록번호 레이블 인접 줄에서만 digit 추출 → 전역 digit concat 금지.
  if (foreignIdRaw == null) {
    final ctxLines = text.split(RegExp(r'[\n\r]+'));
    for (int i = 0; i < ctxLines.length; i++) {
      if (!ForeignIdOcrService._registrationLabelPattern.hasMatch(ctxLines[i])) continue;
      // 레이블 same line(offset=0) 및 바로 다음 line(offset=1) 검사
      for (var offset = 0; offset <= 1 && i + offset < ctxLines.length; offset++) {
        final digits =
            ctxLines[i + offset].replaceAll(RegExp(r'[^0-9]'), '');
        if (digits.length == 13 &&
            RegExp(r'^[5-9]').hasMatch(digits.substring(6))) {
          foreignIdRaw = digits;
          if (kDebugMode) dbgRegSrc = 'CONTEXT_SPACED';
          break;
        }
      }
      if (foreignIdRaw != null) break;
    }
  }

  // ── 체류자격 ──
  final visaMatch = ForeignIdOcrService._visaTypePattern.firstMatch(text);
  if (visaMatch != null) visaType = visaMatch.group(1);

  // ── 체류기간만료일 ──
  final expiryLabelMatch = ForeignIdOcrService._expiryAfterLabelPattern.firstMatch(text);
  if (expiryLabelMatch != null) {
    final y = expiryLabelMatch.group(1)!;
    final m = expiryLabelMatch.group(2)!.padLeft(2, '0');
    final d = expiryLabelMatch.group(3)!.padLeft(2, '0');
    stayExpiryDate = '$y-$m-$d';
  }

  // ── 성명 — semantic zone anchor 기반 ──────────────────────────────────
  //
  // :
  //   1. Pre-look: anchor 직전 2줄에서 인라인 레이블 제거 후 Latin 콘텐츠 추출
  //      (CARD B: "명 NAM NATALIYA PON-" — Name anchor 직전 줄)
  //   2. Inline: anchor 라인에서 레이블 제거 후 동일 라인 값 추출
  //      (CARD B: "Name ENOVNA" → "ENOVNA")
  //   3. Forward: anchor 이후 최대 5줄 스캔 (field boundary에서 중단)
  //   4. 하이픈 체인 조합 후 다중 토큰 우선 선택
  //      (CARD C: 단일 토큰 "KORI"보다 2+ 토큰 "SUKHMINDER SINGH" 우선)

  final allLines = text.split(RegExp(r'[\n\r]+'));

  // Context-aware visa normalization: Fi4 / F4 / F - 4 → F-X
  // context 증거 없이 전역 적용 금지.
  // [A.10] Extended context:
  //   same-line: 체류자격 | 자격 | 재외동포 | Status
  //   OR: 인접 줄(±1)에 "Status" 단독 등장
  if (visaType == null) {
    final visaCtxSameLinePattern =
        RegExp(r'(?:자격|재외동포|Status)', caseSensitive: false);
    final statusOnlyPattern = RegExp(r'^Status\s*$', caseSensitive: false);
    for (var ci = 0; ci < allLines.length; ci++) {
      final line = allLines[ci];
      final hasSameLineCtx = visaCtxSameLinePattern.hasMatch(line);
      final prevTrimmed = ci > 0 ? allLines[ci - 1].trim() : '';
      final nextTrimmed =
          ci + 1 < allLines.length ? allLines[ci + 1].trim() : '';
      final hasAdjacentStatus = statusOnlyPattern.hasMatch(prevTrimmed) ||
          statusOnlyPattern.hasMatch(nextTrimmed);
      if (!hasSameLineCtx && !hasAdjacentStatus) continue;
      final m = ForeignIdOcrService._visaContextFallbackPattern.firstMatch(line);
      if (m != null) {
        final letter = m.group(1)!.toUpperCase();
        final digits = m.group(2)!;
        visaType = '$letter-$digits';
        break;
      }
    }
  }

  anchorLoop:
  for (int ai = 0; ai < allLines.length; ai++) {
    final anchorLine = allLines[ai];
    if (!ForeignIdOcrService._nameLabelPattern.hasMatch(anchorLine)) continue;

    // anchor 라인에서 레이블 제거 후 inline 값
    final inlineRaw =
        anchorLine.replaceFirst(ForeignIdOcrService._nameLabelPattern, '').trim();

    // 프래그먼트 수집 (normalized, rawLine) 순서 리스트
    final fragments = <(String, String)>[];

    // 1. Pre-look: anchor 직전 최대 2줄
    for (int pi = max(0, ai - 2); pi < ai; pi++) {
      final rawLine = allLines[pi].trim();
      if (rawLine.isEmpty) continue;
      if (ForeignIdOcrService._fieldBoundaryPattern.hasMatch(rawLine)) continue;
      final stripped = ForeignIdOcrService._stripNameLabelAndKorean(rawLine);
      if (stripped.isEmpty) continue;
      final norm = ForeignIdOcrService.normalizeForeignLatinName(stripped);
      if (ForeignIdOcrService._isValidNameNormalized(norm)) {
        fragments.add((norm, rawLine));
      } else {
        if (kDebugMode) {
          dbgRejected.add({'text': rawLine, 'reason': 'prelook:invalid'});
        }
      }
    }

    // 2. Inline: anchor 라인 레이블 이후 값
    var inlineFragmentAdded = false; // [A.9]
    if (inlineRaw.isNotEmpty) {
      final norm = ForeignIdOcrService.normalizeForeignLatinName(inlineRaw);
      if (ForeignIdOcrService._isValidNameNormalized(norm)) {
        fragments.add((norm, anchorLine));
        inlineFragmentAdded = true; // [A.9] inline 성공 → forward scan skip
      } else {
        if (kDebugMode) {
          dbgRejected.add({'text': inlineRaw, 'reason': 'inline:invalid'});
        }
      }
    }

    // 3. Forward: anchor 이후 최대 5줄
    // [A.9] inline에서 유효한 이름을 이미 찾았으면 forward scan skip.
    // (예: "성명BAI YUEE" → inline "BAI YUEE" 성공 후 "CHINA P. R." 수집 방지)
    if (!inlineFragmentAdded) {
      for (int fi = ai + 1; fi < allLines.length && fi <= ai + 5; fi++) {
        final rawLine = allLines[fi].trim();
        if (rawLine.isEmpty) continue;
        if (ForeignIdOcrService._fieldBoundaryPattern.hasMatch(rawLine)) break;

        final stripped = ForeignIdOcrService._stripNameLabelAndKorean(rawLine);
        final norm = ForeignIdOcrService.normalizeForeignLatinName(
            stripped.isNotEmpty ? stripped : rawLine);
        if (ForeignIdOcrService._isValidNameNormalized(norm)) {
          fragments.add((norm, rawLine));
        } else {
          if (kDebugMode) {
            dbgRejected.add({'text': rawLine, 'reason': 'forward:invalid'});
          }
        }
      }
    }

    if (fragments.isEmpty) continue;

    // 하이픈 체인 조합 → candidate 리스트
    final candidates = ForeignIdOcrService._assembleNameFragments(fragments);
    if (candidates.isEmpty) continue;

    // 다중 토큰 우선 정렬 (CARD C: KORI 1토큰 < SUKHMINDER SINGH 2토큰)
    candidates.sort((a, b) => ForeignIdOcrService._wordCount(b.$1).compareTo(ForeignIdOcrService._wordCount(a.$1)));

    final best = candidates.first;
    legalName = best.$1;
    legalNameHadDiacritic = best.$2;
    rawNameLines.addAll(best.$3);

    if (kDebugMode) {
      dbgNameSrc = 'ANCHOR';
      // dbgRawName: contributing rawLines에서 diacritic 포함 줄 우선
      dbgRawName = best.$3.firstWhere(
        (r) => r.contains(RegExp(r'[À-ỿ]')),
        orElse: () => best.$3.isNotEmpty ? best.$3.first : '',
      );
    }
    break anchorLoop;
  }

  // ── 성명 — 라틴 대문자 fallback ──────────────────────────────────────
  if (legalName == null) {
    final excludedFromFallback = <String>{};
    for (int i = 0; i < allLines.length - 1; i++) {
      if (ForeignIdOcrService._nationalityLabelPattern.hasMatch(allLines[i])) {
        final next = ForeignIdOcrService.normalizeForeignLatinName(allLines[i + 1].trim());
        if (next.isNotEmpty) excludedFromFallback.add(next);
      }
    }

    for (final m in ForeignIdOcrService._latinNamePattern.allMatches(text)) {
      final rawCandidate = m.group(1)?.trim() ?? '';
      if (rawCandidate.isEmpty) continue;

      final candidate = ForeignIdOcrService.normalizeForeignLatinName(rawCandidate);

      if (candidate.length < 4) {
        if (kDebugMode) dbgRejected.add({'text': rawCandidate, 'reason': 'fallback:too_short'});
        continue;
      }
      if (ForeignIdOcrService._foreignIdPattern.hasMatch(candidate)) {
        if (kDebugMode) dbgRejected.add({'text': rawCandidate, 'reason': 'fallback:looks_like_id'});
        continue;
      }
      if (ForeignIdOcrService._visaTypePattern.hasMatch(candidate)) {
        if (kDebugMode) dbgRejected.add({'text': rawCandidate, 'reason': 'fallback:looks_like_visa'});
        continue;
      }
      if (ForeignIdOcrService._nameLabelKeywords.contains(candidate)) {
        if (kDebugMode) dbgRejected.add({'text': rawCandidate, 'reason': 'fallback:label_keyword'});
        continue;
      }
      if (ForeignIdOcrService._isCardBoilerplate(candidate)) {
        if (kDebugMode) dbgRejected.add({'text': rawCandidate, 'reason': 'fallback:boilerplate'});
        continue;
      }
      if (excludedFromFallback.contains(candidate)) {
        if (kDebugMode) dbgRejected.add({'text': rawCandidate, 'reason': 'fallback:nationality_label_next'});
        continue;
      }

      String finalCandidate = candidate;
      if (finalCandidate.endsWith('-')) {
        final afterPos = text.indexOf(rawCandidate) + rawCandidate.length;
        if (afterPos < text.length) {
          final rest = text.substring(afterPos);
          final contMatch =
              RegExp(r'^[ \t]*[\n\r]+([A-Za-zÀ-ỿ][A-Za-zÀ-ỿ \-]{1,40})')
                  .firstMatch(rest);
          if (contMatch != null) {
            final cont = ForeignIdOcrService.normalizeForeignLatinName(contMatch.group(1)!.trim());
            if (cont.isNotEmpty &&
                !ForeignIdOcrService._isCardBoilerplate(cont) &&
                !ForeignIdOcrService._nameLabelKeywords.contains(cont) &&
                !excludedFromFallback.contains(cont)) {
              finalCandidate = finalCandidate + cont;
            }
          }
        }
      }

      // doc-wide fallback: 단일 단어 → null (LOW confidence)
      // wrong autofill보다 NONE 우선. anchor zone 밖에서 single token은 신뢰도 낮음.
      if (ForeignIdOcrService._wordCount(finalCandidate) < 2) {
        if (kDebugMode) {
          dbgRejected.add({
            'text': rawCandidate,
            'reason': 'fallback:single_token_low_confidence',
          });
        }
        continue;
      }

      legalName = finalCandidate;
      // diacritic flag는 실제 accent/extended-Latin 문자가
      // 정규화된 경우에만 true. 단순 대소문자 변환·공백 정규화는 해당 없음.
      legalNameHadDiacritic = rawCandidate.contains(RegExp(r'[À-ỿ]'));
      rawNameLines.add(rawCandidate);
      if (kDebugMode) {
        dbgNameSrc = 'FALLBACK';
        dbgRawName = rawCandidate;
      }
      break;
    }
  }

  // ── Parser I/O 디버그 출력 ──────────────────────────────────────────────
  if (kDebugMode) {
    debugPrint('=== OCR PARSER (pass1) ===');
    if (dbgRawName.isNotEmpty && dbgRawName != legalName) {
      debugPrint('  rawNameCandidate: $dbgRawName');
      debugPrint('  normalizedNameCandidate: ${legalName ?? "(none)"}');
    } else {
      debugPrint('  nameCandidate: ${legalName ?? "(none)"}');
    }
    debugPrint('  nameCandidateSource: $dbgNameSrc');
    debugPrint('  legalNameHadDiacritic: $legalNameHadDiacritic');
    debugPrint('  rawNameLines: $rawNameLines');
    final rawId = foreignIdRaw;
    final maskedReg = rawId != null && rawId.length == 13
        ? '${rawId.substring(0, 6)}-${rawId[6]}******'
        : '(none)';
    debugPrint('  registrationCandidate: $maskedReg');
    debugPrint('  registrationSource: $dbgRegSrc');
    debugPrint('  visaType: ${visaType ?? "(none)"}');
    debugPrint('  stayExpiryDate: ${stayExpiryDate ?? "(none)"}');
    if (dbgRejected.isNotEmpty) {
      debugPrint('  rejectedNameCandidates:');
      for (final r in dbgRejected) {
        debugPrint('    { text: "${r['text']}", reason: ${r['reason']} }');
      }
    }
    debugPrint('=== END OCR PARSER ===');
  }

  return (
    ForeignIdOcrResult(
      legalName: legalName,
      foreignIdRaw: foreignIdRaw,
      visaType: visaType,
      stayExpiryDate: stayExpiryDate,
      legalNameFailed: legalName == null,
      foreignIdFailed: foreignIdRaw == null,
      visaTypeFailed: visaType == null,
      stayExpiryFailed: stayExpiryDate == null,
      legalNameHadDiacritic: legalNameHadDiacritic,
      legalNameOcrSource: legalName != null ? 'FULL_OCR' : 'NONE',
    ),
    dbgRawName,
    List<String>.unmodifiable(rawNameLines),
  );
}
