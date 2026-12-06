#!/usr/bin/env bash
# [12-05 뿌리 조치] Firestore/Storage rules 시험 실행기 — release 관문에서 부른다.
#
#   왜: rules-test 묶음이 정기 검사 밖에 있어 11-20·11-28 잠금 뒤 낡은 기대 48건이 쌓였다(실제 회귀 0 · 판별에 반나절).
#       또 Windows 에서 `firebase emulators:exec` 가 끝나도 Firestore 에뮬레이터(java)가 남아 다음 실행이 '포트 사용 중'으로 막혔다.
#   하는 일:
#     1. 시작 전 6060(firestore)·6061(storage) 이 비어 있어야 한다 — 남이 쓰는 에뮬레이터를 죽이지 않는다(STOP).
#     2. emulators:exec 로 firestore+storage 를 띄워 rules-test 전체(jest)를 돌린다. 규칙 = 저장소 루트 firestore.rules · storage.rules.
#     3. 끝난 뒤 이 실행이 띄운 것만(시작 전 비어 있던 포트의 java) 정리한다.
#   사용: bash scripts/rules_test.sh [로그 경로]   · 종료 코드 0 = 실패 0
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LOG="${1:-D:/AlFit-evidence/tmp/rules_test_$(date -u +%Y%m%dT%H%M%SZ).txt}"
export TEMP=D:/AlFit-evidence/tmp TMP=D:/AlFit-evidence/tmp
mkdir -p "$(dirname "$LOG")" "$TEMP"

listeners() { netstat -ano | awk '$2 ~ /^127\.0\.0\.1:(6060|6061)$/ && $4 == "LISTENING" {print $5}' | sort -u; }

pre=$(listeners)
if [ -n "$pre" ]; then
  echo "STOP rules_test: 에뮬레이터 포트(6060/6061)를 다른 프로세스가 쓰고 있다(PID $pre) — 끝난 뒤 다시"; exit 3
fi

cd "$ROOT" || exit 3
firebase emulators:exec --only firestore,storage --project alfit-89567 "cd rules-test && npx jest --runInBand" > "$LOG" 2>&1
rc=$?

# 이 실행이 남긴 에뮬레이터 정리(시작 전 포트가 비어 있었으므로 지금 있는 것은 이 실행의 것).
for pid in $(listeners); do
  name=$(tasklist //FI "PID eq $pid" //FO CSV //NH 2>/dev/null | cut -d, -f1 | tr -d '"')
  [ "$name" = "java.exe" ] && taskkill //PID "$pid" //F >/dev/null 2>&1 && echo "rules_test: 남은 에뮬레이터 정리 PID $pid"
done

grep -E "^Tests:|^Test Suites:" "$LOG"
echo "rules_test: rc=$rc log=$LOG"
exit $rc
