#!/usr/bin/env bash
set -euo pipefail

gate="$(cd "$(dirname "$0")" && pwd)/check-coverage.py"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# Baseline floor: 807/1000 = 80.7%, over two source files.
cat >"$work/baseline.json" <<'JSON'
{"linesHit": 807, "linesFound": 1000, "files": ["src/A.sol", "src/B.sol"]}
JSON

# expect pass|fail NAME REPORT MESSAGE [BASELINE]: a failure must exit 1 and print MESSAGE.
# report HIT_A FOUND_A HIT_B FOUND_B: LCOV with both baseline files plus a test file that must be ignored.
report() {
  printf 'SF:src/A.sol\nLH:%s\nLF:%s\nend_of_record\n' "$1" "$2"
  printf 'SF:src/B.sol\nLH:%s\nLF:%s\nend_of_record\n' "$3" "$4"
  printf 'SF:test/Mock.sol\nLH:0\nLF:500\nend_of_record\n'
}

expect() {
  local want=$1 name=$2 input=$3 message=$4 baseline=${5:-$work/baseline.json} status=0
  python3 "$gate" "$baseline" "$input" >"$work/out" 2>&1 || status=$?
  if { [[ $want == pass ]] && ((status != 0)); } ||
    { [[ $want == fail ]] && { ((status != 1)) || ! grep -qF -- "$message" "$work/out"; }; }; then
    printf '%s: expected %s, exit %s\n' "$name" "$want" "$status" >&2
    cat "$work/out" >&2
    return 1
  fi
}

report 450 500 450 500 >"$work/pass.lcov"
expect pass "above floor" "$work/pass.lcov" ""

report 404 500 403 500 >"$work/boundary.lcov"
expect pass "exactly at floor" "$work/boundary.lcov" ""

report 403 500 403 500 >"$work/below.lcov"
expect fail "one line below floor" "$work/below.lcov" "fell below"

report 460 500 459 500 >"$work/below-919.lcov"
cat >"$work/baseline-920.json" <<'JSON'
{"linesHit": 920, "linesFound": 1000, "files": ["src/A.sol", "src/B.sol"]}
JSON
expect fail "919/1000 below 92.0% floor" "$work/below-919.lcov" "fell below" "$work/baseline-920.json"

printf 'SF:src/A.sol\nLH:500\nLF:500\nend_of_record\n' >"$work/missing.lcov"
expect fail "baseline source file missing" "$work/missing.lcov" "baseline source records missing"

: >"$work/empty.lcov"
expect fail "empty report" "$work/empty.lcov" "no measurable src/ records"

printf 'SF:test/Mock.sol\nLH:1\nLF:1\nend_of_record\n' >"$work/no-src.lcov"
expect fail "no src/ records" "$work/no-src.lcov" "no measurable src/ records"

printf 'SF:src/A.sol\nLH:many\nLF:500\nend_of_record\n' >"$work/malformed.lcov"
expect fail "non-numeric counts" "$work/malformed.lcov" "invalid literal"

printf 'SF:src/A.sol\nLF:500\nend_of_record\n' >"$work/no-hits.lcov"
expect fail "missing LH field" "$work/no-hits.lcov" "'LH'"

{ report 450 500 450 500; printf 'SF:src/C.sol\nLH:1\nLH:1\nLF:500\nend_of_record\n'; } >"$work/dup-field.lcov"
expect fail "duplicate LCOV field" "$work/dup-field.lcov" "duplicate LCOV field: LH"

report 600 500 450 500 >"$work/overcount.lcov"
expect fail "hits exceed lines" "$work/overcount.lcov" "invalid source counts: src/A.sol"

{ report 450 500 450 500; printf 'SF:src/A.sol\nLH:1\nLF:1\nend_of_record\n'; } >"$work/dup.lcov"
expect fail "duplicate source record" "$work/dup.lcov" "invalid or duplicate source path: src/A.sol"

{ report 450 500 450 500; printf 'SF:src/../x.sol\nLH:1\nLF:1\nend_of_record\n'; } >"$work/traversal.lcov"
expect fail "path traversal source" "$work/traversal.lcov" "invalid or duplicate source path: src/../x.sol"

expect fail "unreadable report" "$work/absent.lcov" "absent.lcov"
expect fail "unreadable baseline" "$work/pass.lcov" "absent.json" "$work/absent.json"

printf '{"linesHit": 0, "linesFound": 1000, "files": ["src/A.sol"]}' >"$work/zero.json"
expect fail "invalid measured baseline" "$work/pass.lcov" "invalid measured baseline" "$work/zero.json"

printf '{"linesHit": 807' >"$work/bad.json"
expect fail "malformed baseline JSON" "$work/pass.lcov" "Expecting" "$work/bad.json"

echo "check-coverage tests passed"
