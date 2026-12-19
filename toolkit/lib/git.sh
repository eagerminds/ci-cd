# shellcheck shell=bash
# -----------------------------------------------------------------------------
# git.sh - git helpers used by the release operation.
# -----------------------------------------------------------------------------

[[ -n "${_CICD_GIT_LOADED:-}" ]] && return 0
_CICD_GIT_LOADED=1

git_require_repo() {
  require_cmd git
  git rev-parse --is-inside-work-tree >/dev/null 2>&1 || die_pre "Not a git repository: ${CICD_WORKDIR}"
}

git_configure_identity() {
  git config user.name >/dev/null 2>&1 && [[ -z "${CICD_GIT_USER_NAME:-}" ]] && return 0
  git config user.name "${CICD_GIT_USER_NAME:-github-actions[bot]}"
  git config user.email "${CICD_GIT_USER_EMAIL:-41898282+github-actions[bot]@users.noreply.github.com}"
}

# git_configure_push_token : with CICD_GIT_TOKEN (a GitHub App token or a
# fine-grained token with contents: write), pushes use it instead of the
# credentials of the checkout. Needed when the pushed tag must trigger
# workflows: pushes made with GITHUB_TOKEN do not.
git_configure_push_token() {
  [[ -n "${CICD_GIT_TOKEN:-}" ]] || return 0
  mask "$CICD_GIT_TOKEN"
  local basic
  basic="$(printf 'x-access-token:%s' "$CICD_GIT_TOKEN" | base64 | tr -d '\n')"
  mask "$basic"
  # Replaces the header that actions/checkout persists for the same host: in
  # .git/config (checkout v4) or in a file it includes (v6 and later). An empty
  # value resets the headers git collected so far, so it sends only this one
  # (two Authorization headers fail with HTTP 400).
  local key="http.https://github.com/.extraheader"
  git config --local --unset-all "$key" 2>/dev/null || true
  git config --local --add "$key" ''
  git config --local --add "$key" "AUTHORIZATION: basic ${basic}"
}

# git_require_clean : no modified tracked files.
git_require_clean() {
  local changes
  changes="$(git status --porcelain --untracked-files=no)"
  [[ -z "$changes" ]] || die_pre "Working tree has uncommitted changes to tracked files:
${changes}"
}

# git_current_branch : branch being built (CI or local).
git_current_branch() {
  if [[ -n "$CTX_BRANCH" ]]; then printf '%s' "$CTX_BRANCH"; return; fi
  git rev-parse --abbrev-ref HEAD
}

git_remote_tag_exists() {
  [[ -n "$(git ls-remote --tags origin "refs/tags/$1" 2>/dev/null)" ]]
}

# git_require_up_to_date BRANCH : HEAD must be the tip of origin/BRANCH, so a
# release never rewrites or skips commits pushed meanwhile.
git_require_up_to_date() {
  local branch="$1" remote_sha local_sha
  remote_sha="$(git ls-remote origin "refs/heads/${branch}" | awk '{print $1}')"
  local_sha="$(git rev-parse HEAD)"
  [[ -n "$remote_sha" ]] || die_pre "Branch '${branch}' not found on origin."
  [[ "$remote_sha" == "$local_sha" ]] || die_pre "Branch '${branch}' moved on origin (${remote_sha:0:7}) since this pipeline started (${local_sha:0:7}). Re-run the release on the latest commit."
}
