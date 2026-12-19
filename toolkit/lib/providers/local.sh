# shellcheck shell=bash
# -----------------------------------------------------------------------------
# providers/local.sh - runs outside any CI (a developer machine with the
# runner image). The context comes from git; there is no OIDC.
# -----------------------------------------------------------------------------

provider_local_detect() { return 0; }

provider_local_context() {
  CTX_ROOT="$PWD"
  CTX_CI=false
  local top origin
  top="$(git rev-parse --show-toplevel 2>/dev/null || echo "$CICD_WORKDIR")"
  CTX_REPO_SLUG="$(basename "$top")"
  CTX_REPO="$CTX_REPO_SLUG"
  CTX_OWNER=""
  CTX_REPO_URL=""
  origin="$(git config --get remote.origin.url 2>/dev/null || true)"
  # git@github.com:owner/repo.git or https://github.com/owner/repo(.git)
  if [[ "$origin" =~ ^(git@|https://)([^/:]+)[:/]([^/]+)/([^/]+)$ ]]; then
    CTX_OWNER="${BASH_REMATCH[3]}"
    CTX_REPO_SLUG="${BASH_REMATCH[4]%.git}"
    CTX_REPO="${CTX_OWNER}/${CTX_REPO_SLUG}"
    CTX_REPO_URL="https://${BASH_REMATCH[2]}/${CTX_REPO}"
  fi
  CTX_COMMIT="$(git rev-parse --verify -q HEAD 2>/dev/null || true)"
  CTX_BRANCH="$(git rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
  [[ "$CTX_BRANCH" == "HEAD" ]] && CTX_BRANCH=""
  CTX_TAG="" CTX_PR_ID="" CTX_PR_DEST="" CTX_DEFAULT_BRANCH=""
  CTX_BUILD_NUMBER=0
  CTX_RUN_ID="" CTX_RUN_ATTEMPT=""
  CTX_ACTOR="${USER:-unknown}"
  CTX_PIPELINE_URL=""
  return 0
}

provider_local_oidc_token() { return 1; }
provider_local_oidc_hint() { printf '%s' "OIDC is only available in CI; locally, use AWS credentials of your own (AWS_PROFILE or environment variables)."; }
provider_local_summary() { return 0; }
