# shellcheck shell=bash
# -----------------------------------------------------------------------------
# providers/github.sh - GitHub Actions adapter.
#
# Fills the CTX_* variables from the default variables of GitHub Actions and
# requests OIDC tokens from the Actions runtime (the job needs
# `permissions: id-token: write`).
# -----------------------------------------------------------------------------

provider_github_detect() { [[ "${GITHUB_ACTIONS:-}" == true ]]; }

provider_github_context() {
  CTX_ROOT="${GITHUB_WORKSPACE:-$PWD}"
  CTX_CI=true
  CTX_REPO="${GITHUB_REPOSITORY:-}"
  CTX_OWNER="${GITHUB_REPOSITORY_OWNER:-${CTX_REPO%%/*}}"
  CTX_REPO_SLUG="${CTX_REPO#*/}"
  CTX_REPO_URL="${GITHUB_SERVER_URL:-https://github.com}/${CTX_REPO}"
  CTX_COMMIT="${GITHUB_SHA:-}"
  CTX_BRANCH="" CTX_TAG="" CTX_PR_ID="" CTX_PR_DEST=""
  if [[ "${GITHUB_REF:-}" =~ ^refs/pull/([0-9]+)/ ]]; then
    # pull_request events: GITHUB_SHA is the merge commit of the PR.
    CTX_PR_ID="${BASH_REMATCH[1]}"
    CTX_BRANCH="${GITHUB_HEAD_REF:-}"
    CTX_PR_DEST="${GITHUB_BASE_REF:-}"
  elif [[ "${GITHUB_REF_TYPE:-}" == tag ]]; then
    CTX_TAG="${GITHUB_REF_NAME:-}"
  else
    CTX_BRANCH="${GITHUB_REF_NAME:-}"
  fi
  CTX_DEFAULT_BRANCH=""
  if [[ -r "${GITHUB_EVENT_PATH:-}" ]] && command -v jq >/dev/null 2>&1; then
    CTX_DEFAULT_BRANCH="$(jq -r '.repository.default_branch // empty' "$GITHUB_EVENT_PATH" 2>/dev/null || true)"
  fi
  CTX_BUILD_NUMBER="${GITHUB_RUN_NUMBER:-0}"
  CTX_RUN_ID="${GITHUB_RUN_ID:-}"
  CTX_RUN_ATTEMPT="${GITHUB_RUN_ATTEMPT:-}"
  CTX_ACTOR="${GITHUB_TRIGGERING_ACTOR:-${GITHUB_ACTOR:-unknown}}"
  CTX_PIPELINE_URL=""
  [[ -n "$CTX_RUN_ID" ]] && CTX_PIPELINE_URL="${CTX_REPO_URL}/actions/runs/${CTX_RUN_ID}"
  return 0
}

# provider_github_oidc_token AUDIENCE : prints an OIDC token for AUDIENCE, or
# fails when the job cannot request one.
provider_github_oidc_token() {
  local audience="$1" response token
  [[ -n "${ACTIONS_ID_TOKEN_REQUEST_URL:-}" && -n "${ACTIONS_ID_TOKEN_REQUEST_TOKEN:-}" ]] || return 1
  require_cmd curl
  require_cmd jq
  mask "$ACTIONS_ID_TOKEN_REQUEST_TOKEN"
  response="$(curl -fsS --retry 3 -H "Authorization: bearer ${ACTIONS_ID_TOKEN_REQUEST_TOKEN}" \
    "${ACTIONS_ID_TOKEN_REQUEST_URL}&audience=${audience}")" \
    || die_pre "Could not get an OIDC token from GitHub Actions for audience ${audience}."
  token="$(jq -r '.value // empty' <<< "$response")"
  [[ -n "$token" ]] || die_pre "GitHub Actions returned no OIDC token for audience ${audience}."
  mask "$token"
  printf '%s' "$token"
}

# Hint shown when an operation needs an OIDC token that is not available.
provider_github_oidc_hint() { printf '%s' "Add 'permissions: id-token: write' to the job."; }

# provider_github_summary MARKDOWN : appends to the summary of the job.
provider_github_summary() {
  [[ -n "${GITHUB_STEP_SUMMARY:-}" && -w "${GITHUB_STEP_SUMMARY:-}" ]] || return 0
  printf '%s\n' "$1" >> "$GITHUB_STEP_SUMMARY" 2>/dev/null || true
}
