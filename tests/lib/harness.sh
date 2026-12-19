# shellcheck shell=bash
# -----------------------------------------------------------------------------
# Minimal test harness (no dependencies besides bash >= 4.4, git, jq, zip).
#
# Each tests/**/*.test.sh file defines test_* functions. Every test runs in a
# subshell with a fresh sandbox:
#   $TEST_TMP/project   working directory (a git repository)
#   $TEST_TMP/bin       mocks, first in PATH (see `mock`)
#   $TEST_TMP/calls.log every mocked invocation, one per line
# -----------------------------------------------------------------------------

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CICD_BIN="$REPO_ROOT/toolkit/bin/cicd"

_sandbox() {
  TEST_TMP="$(mktemp -d "${TMPDIR:-/tmp}/cicd-test.XXXXXX")"
  trap 'rm -rf "$TEST_TMP"' EXIT
  mkdir -p "$TEST_TMP/project" "$TEST_TMP/bin"
  : > "$TEST_TMP/calls.log"
  export TEST_TMP MOCK_LOG="$TEST_TMP/calls.log"
  export PATH="$TEST_TMP/bin:$PATH"
  # Clean environment: no CI or toolkit variables leak into tests.
  local v
  for v in $(compgen -e | grep -E '^(GITHUB_|ACTIONS_|RUNNER_|CICD_|AWS_|SONAR_|CODEARTIFACT_|NPM_TOKEN)'); do unset "$v"; done
  export NO_COLOR=1 GIT_CONFIG_NOSYSTEM=1 HOME="$TEST_TMP"
  git config --global user.name test >/dev/null
  git config --global user.email test@example.com
  git config --global init.defaultBranch main
  git config --global advice.detachedHead false
  cd "$TEST_TMP/project" || exit 1
  git init -q .
}

# load_lib : source the toolkit libraries for function-level tests.
load_lib() {
  export CICD_HOME="$REPO_ROOT/toolkit"
  local l
  for l in core cli context version aws git github-api pull-request codeartifact sonar apple tech targets/github-packages targets/github-releases; do
    # shellcheck disable=SC1090
    source "$CICD_HOME/lib/$l.sh"
  done
}

# mock NAME [BODY] : fake executable logging its invocation then running BODY.
mock() {
  local name="$1" body="${2:-exit 0}"
  cat > "$TEST_TMP/bin/$name" <<EOF
#!/usr/bin/env bash
printf '%s\n' "$name \$*" >> "\$MOCK_LOG"
$body
EOF
  chmod +x "$TEST_TMP/bin/$name"
}

# github_env [RUN_NUMBER] [BRANCH] : simulated GitHub Actions run on BRANCH
# (default: main) of eagerminds/demo-app, at the current commit.
github_env() {
  export GITHUB_ACTIONS=true GITHUB_RUN_NUMBER="${1:-42}" GITHUB_RUN_ID="$((9000 + ${1:-42}))" GITHUB_RUN_ATTEMPT=1
  export GITHUB_SHA
  GITHUB_SHA="$(git rev-parse HEAD 2>/dev/null || echo 3f2a9c1d00000000000000000000000000000000)"
  export GITHUB_REPOSITORY=eagerminds/demo-app GITHUB_REPOSITORY_OWNER=eagerminds GITHUB_SERVER_URL=https://github.com
  export GITHUB_WORKSPACE="$TEST_TMP/project" GITHUB_ACTOR=octocat
  github_branch "${2:-main}"
}

github_branch() {
  export GITHUB_REF="refs/heads/$1" GITHUB_REF_NAME="$1" GITHUB_REF_TYPE=branch
  unset GITHUB_HEAD_REF GITHUB_BASE_REF
}

github_tag() {
  export GITHUB_REF="refs/tags/$1" GITHUB_REF_NAME="$1" GITHUB_REF_TYPE=tag
  unset GITHUB_HEAD_REF GITHUB_BASE_REF
}

# github_pr NUMBER [HEAD] [BASE] : pull_request event.
github_pr() {
  export GITHUB_REF="refs/pull/$1/merge" GITHUB_REF_NAME="$1/merge" GITHUB_REF_TYPE=branch
  export GITHUB_HEAD_REF="${2:-feature/x}" GITHUB_BASE_REF="${3:-main}"
}

# aws_env : AWS role and region, with an OIDC token from the (mocked) runtime.
aws_env() {
  export CICD_AWS_REGION=eu-west-1 CICD_AWS_ROLE_ARN=arn:aws:iam::123456789012:role/deploy CICD_AWS_ACCOUNT_ID=123456789012
  export ACTIONS_ID_TOKEN_REQUEST_URL="https://token.actions.example/id?api-version=2.0"
  export ACTIONS_ID_TOKEN_REQUEST_TOKEN=REQUEST-TOKEN-SECRET
  mock curl 'echo "{\"value\":\"header.payload.signature\"}"'
}

commit_all() {
  git add -A >/dev/null
  git commit -q -m "${1:-init}"
}

# run_cicd ARGS... : sets STATUS, OUT (stdout), ERR (stderr)
run_cicd() {
  STATUS=0
  "$CICD_BIN" "$@" > "$TEST_TMP/stdout" 2> "$TEST_TMP/stderr" || STATUS=$?
  OUT="$(cat "$TEST_TMP/stdout")"
  ERR="$(cat "$TEST_TMP/stderr")"
}

# --- assertions --------------------------------------------------------------
fail() {
  printf '    ✘ %s\n' "$*" >&2
  if [[ -n "${ERR:-}" ]]; then printf '      --- stderr ---\n%s\n' "$(tail -n 25 <<< "$ERR" | sed 's/^/      /')" >&2; fi
  exit 1
}

assert_eq() { [[ "$1" == "$2" ]] || fail "expected '$2', got '$1'${3:+ ($3)}"; }
assert_status() { [[ "$STATUS" == "$1" ]] || fail "expected exit status $1, got $STATUS"; }
assert_contains() { [[ "$1" == *"$2"* ]] || fail "expected to contain '$2'${3:+ ($3)}"; }
assert_not_contains() { [[ "$1" != *"$2"* ]] || fail "expected NOT to contain '$2'${3:+ ($3)}"; }
assert_called() { grep -qF -- "$1" "$MOCK_LOG" || fail "expected a call matching '$1'. Calls:
$(sed 's/^/      /' "$MOCK_LOG")"; }
assert_not_called() { ! grep -qF -- "$1" "$MOCK_LOG" || fail "unexpected call matching '$1'"; }
assert_file() { [[ -e "$1" ]] || fail "expected file $1"; }
assert_no_file() { [[ ! -e "$1" ]] || fail "unexpected file $1"; }

# mock_github_api : curl answering the GitHub API from the routes added with
# gh_route. Every request is logged in $TEST_TMP/gh/requests ("METHOD URL"),
# the last body sent with each method in $TEST_TMP/gh/last-<METHOD> and the
# Authorization header in $TEST_TMP/gh/auth. Unknown requests get a 500.
mock_github_api() {
  mkdir -p "$TEST_TMP/gh"
  : > "$TEST_TMP/gh/routes"
  : > "$TEST_TMP/gh/requests"
  mock curl '
out=/dev/null method=GET url="" data=""
while (($#)); do
  case "$1" in
    -o) out="$2"; shift ;;
    -X) method="$2"; shift ;;
    --data-binary) data="${2#@}"; shift ;;
    --upload-file) data="$2"; shift ;;
    -H) [[ "$2" == @* ]] && cp "${2#@}" "$TEST_TMP/gh/auth"; shift ;;
    -w) shift ;;
    -*) ;;
    *) url="$1" ;;
  esac
  shift
done
printf "%s %s\n" "$method" "$url" >> "$TEST_TMP/gh/requests"
[[ -n "$data" ]] && cp "$data" "$TEST_TMP/gh/last-$method"
while IFS=" " read -r m u status body; do
  # shellcheck disable=SC2053
  if [[ "$m" == "$method" && "$url" == $u ]]; then
    cat "$TEST_TMP/gh/$body" > "$out"
    printf "%s" "$status"
    exit 0
  fi
done < "$TEST_TMP/gh/routes"
printf "{\"message\":\"unexpected %s %s\"}" "$method" "$url" > "$out"
printf 500'
}

# gh_route METHOD URL_PATTERN STATUS [BODY] : answer of mock_github_api (the
# first matching route wins; URL_PATTERN is a glob).
gh_route() {
  local n
  n="body-$(wc -l < "$TEST_TMP/gh/routes" | tr -d ' ')"
  printf '%s' "${4:-}" > "$TEST_TMP/gh/$n"
  printf '%s %s %s %s\n' "$1" "$2" "$3" "$n" >> "$TEST_TMP/gh/routes"
}
