#!/usr/bin/env bash
# [A6 TIME] 시간대 4가지로 시계·KST 시험을 돌린다 — `bash tools/time/run_tz_matrix.sh [시험 경로...]` (기본 test/time).
#   Dart 는 POSIX TZ 만 읽는다. Windows 는 3글자 이름 · 일광절약 규칙 미적용이라 고정 오프셋으로 준다
#   (TZ=Asia/Seoul 같은 IANA 이름은 Windows 에서 조용히 무시된다 → A6_TZ_OFFSET_MIN 으로 실제 적용을 시험이 확인).
#   KST-9 = Asia/Seoul · UTC0 = UTC · PST8 = America/Los_Angeles(겨울) · NZS-13 = Pacific/Auckland(여름).
set -u
cd "$(dirname "$0")/../.."
targets=("$@")
[ ${#targets[@]} -eq 0 ] && targets=(test/time)
fail=0
for pair in "KST-9:540" "UTC0:0" "PST8:-480" "NZS-13:780"; do
  tz="${pair%%:*}"; off="${pair##*:}"
  echo "=== TZ=$tz (기대 오프셋 ${off}분)"
  if TZ="$tz" A6_TZ_OFFSET_MIN="$off" flutter test --no-pub "${targets[@]}"; then
    echo "=== TZ=$tz 통과"
  else
    echo "=== TZ=$tz 실패"; fail=1
  fi
done
exit $fail
