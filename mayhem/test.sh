#!/usr/bin/env bash
# Runs rocksplicator's own functional tests, built by build.sh with upstream's normal flags
# (build/mayhem/test): the upstream gtest suites for the code the fuzz targets reach
# (common/tests/{parse_config,dbconfig,segment_utils}_test.cpp), plus a known-answer check of
# tgrep decoding a framed thrift-binary CALL from a pcap. Emits a CTRF report.
set -uo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH
: "${MAYHEM_JOBS:=$(nproc)}"
cd "$SRC"

emit_ctrf() {
  local tool="$1" passed="$2" failed="$3" skipped="${4:-0}" pending="${5:-0}" other="${6:-0}"
  local tests=$(( passed + failed + skipped + pending + other ))
  cat > "${CTRF_REPORT:-$SRC/ctrf-report.json}" <<JSON
{
  "results": {
    "tool": { "name": "$tool" },
    "summary": {
      "tests": $tests,
      "passed": $passed,
      "failed": $failed,
      "pending": $pending,
      "skipped": $skipped,
      "other": $other
    }
  }
}
JSON
  printf 'CTRF {"results":{"tool":{"name":"%s"},"summary":{"tests":%d,"passed":%d,"failed":%d,"pending":%d,"skipped":%d,"other":%d}}}\n' \
    "$tool" "$tests" "$passed" "$failed" "$pending" "$skipped" "$other"
  [ "$failed" -eq 0 ]
}

T="$SRC/build/mayhem/test/bin"
passed=0
failed=0
tmp="$(mktemp -d "${TMPDIR:-/tmp}/rocksplicator-test.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

# Expected gtest case counts: a binary that exits 0 without running them is a failure.
declare -A EXPECTED=([parse_config_test]=1 [dbconfig_test]=4 [segment_utils_test]=4)
for t in parse_config_test dbconfig_test segment_utils_test; do
  if [ ! -x "$T/$t" ]; then
    echo "MISSING $T/$t (run mayhem/build.sh first)" >&2
    failed=$(( failed + EXPECTED[$t] ))
    continue
  fi
  (cd "$tmp" && "$T/$t") > "$tmp/$t.log" 2>&1
  rc=$?
  ok=$(sed -n 's/^\[  PASSED  \] \([0-9]*\) test.*/\1/p' "$tmp/$t.log" | tail -1)
  bad=$(sed -n 's/^\[  FAILED  \] \([0-9]*\) test.*/\1/p' "$tmp/$t.log" | tail -1)
  ok=${ok:-0}
  bad=${bad:-0}
  missing=$(( EXPECTED[$t] - ok - bad ))
  [ "$missing" -gt 0 ] || missing=0
  [ "$rc" -eq 0 ] || [ "$bad" -gt 0 ] || bad=1
  echo "$t: rc=$rc passed=$ok failed=$bad missing=$missing"
  [ "$bad" -eq 0 ] && [ "$missing" -eq 0 ] || cat "$tmp/$t.log"
  passed=$(( passed + ok ))
  failed=$(( failed + bad + missing ))
done

# tgrep known answer: the shipped pcap holds one 4-byte-framed thrift binary CALL "ping", seq 1.
out="$("$T/tgrep" --file mayhem/tgrep/testsuite/ping_call.pcap 2>/dev/null)"
if printf '%s\n' "$out" | grep -q 'CALL ping seq#: 1'; then
  echo "tgrep_ping_call: ok"
  passed=$(( passed + 1 ))
else
  echo "tgrep_ping_call: FAILED, got: $out"
  failed=$(( failed + 1 ))
fi

emit_ctrf "gtest" "$passed" "$failed"
