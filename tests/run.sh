#!/usr/bin/env bash
# Runs the toolkit test suite: tests/run.sh [FILTER]
#   FILTER  optional substring to select test files or test functions.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FILTER="${1:-}"
passed=0 failed=0 failures=()

for file in "$ROOT"/unit/*.test.sh; do
  [[ -f "$file" ]] || continue
  name="$(basename "$file" .test.sh)"
  # shellcheck disable=SC2046
  tests=$(bash -c "source '$ROOT/lib/harness.sh'; source '$file'; declare -F" | awk '{print $3}' | grep '^test_')
  [[ -n "$tests" ]] || continue
  printf '%s\n' "$name"
  for t in $tests; do
    if [[ -n "$FILTER" && "$name" != *"$FILTER"* && "$t" != *"$FILTER"* ]]; then continue; fi
    # shellcheck disable=SC1090
    if ( source "$ROOT/lib/harness.sh"; source "$file"; _sandbox; set -e; "$t" ) 2> "${TMPDIR:-/tmp}/cicd-test-err.$$"; then
      printf '  ✔ %s\n' "${t#test_}"
      passed=$((passed + 1))
    else
      printf '  ✘ %s\n' "${t#test_}"
      sed 's/^/  /' "${TMPDIR:-/tmp}/cicd-test-err.$$"
      failed=$((failed + 1))
      failures+=("$name::${t#test_}")
    fi
  done
done
rm -f "${TMPDIR:-/tmp}/cicd-test-err.$$"

printf '\n%d passed, %d failed\n' "$passed" "$failed"
if ((failed)); then
  printf '  - %s\n' "${failures[@]}"
  exit 1
fi
