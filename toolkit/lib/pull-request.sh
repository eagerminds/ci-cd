# shellcheck shell=bash
# -----------------------------------------------------------------------------
# pull-request.sh - the pull request of the pipeline (GitHub): a comment kept
# up to date and the reviewers that approved it. Used by 'cicd pr'. The calls
# use GITHUB_TOKEN, the token of the job (the cicd action passes it).
# -----------------------------------------------------------------------------

[[ -n "${_CICD_PULL_REQUEST_LOADED:-}" ]] && return 0
_CICD_PULL_REQUEST_LOADED=1

# GitHub refuses comments longer than 65536 characters.
readonly PR_COMMENT_MAX=65000

# pr_github : GitHub API credentials and the coordinates of the pull request
# (PR_API: https://api.github.com/repos/<owner>/<repo>).
pr_github() {
  [[ "$CTX_PROVIDER" == github ]] || die_pre "Pull requests are supported on GitHub (provider: ${CTX_PROVIDER})."
  require_value "GITHUB_TOKEN (the token of the job; the cicd action passes it)" "${GITHUB_TOKEN:-}"
  gh_api_init "$GITHUB_TOKEN"
  PR_API="$(gh_api_base)/repos/${CTX_REPO}"
}

# pr_from_fork : true when the pull request comes from a fork (read-only token).
pr_from_fork() {
  [[ -n "${GITHUB_EVENT_PATH:-}" && -f "${GITHUB_EVENT_PATH:-}" ]] || return 1
  [[ "$(jq -r '.pull_request.head.repo.fork // false' "$GITHUB_EVENT_PATH" 2>/dev/null)" == true ]]
}

# pr_comment FILE MARKER [MODE] : writes the Markdown of FILE as the comment of
# MARKER in the pull request of the pipeline, or updates it. MODE:
#   create       (default) create the comment when it does not exist
#   update-only  only update an existing comment (e.g. "no changes anymore")
# Outside a pull request it does nothing.
pr_comment() {
  local file="$1" marker="$2" mode="${3:-create}" tag body req comments id
  [[ -n "$CTX_PR_ID" ]] || { log_info "Not a pull request pipeline: there is no pull request to comment on."; return 0; }
  tag="<!-- cicd:${marker} -->"
  body="$(tmp_file)"
  { printf '%s\n' "$tag"; cat "$file"; } > "$body"
  if (( $(wc -m < "$body") > PR_COMMENT_MAX )); then
    log_warn "The comment is longer than GitHub accepts: truncated."
    { head -c "$PR_COMMENT_MAX" "$body"; printf '\n\n… (truncated: see the logs of the pipeline)\n'; } > "${body}.cut"
    mv "${body}.cut" "$body"
  fi
  if is_dry_run; then
    log_warn "Dry-run: the comment '${marker}' of pull request #${CTX_PR_ID} was not written."
    return 0
  fi

  pr_github
  req="$(tmp_file)"
  jq -n --rawfile b "$body" '{body: $b}' > "$req"
  comments="$(tmp_file)"
  gh_api_pages "${PR_API}/issues/${CTX_PR_ID}/comments" > "$comments" \
    || gh_api_fail "Reading the comments of pull request #${CTX_PR_ID}" "The job needs 'permissions: pull-requests: write'."
  id="$(jq -r --arg t "$tag" 'select((.body // "") | startswith($t)) | .id' "$comments" | head -n1)"
  if [[ -n "$id" ]]; then
    gh_api PATCH "${PR_API}/issues/comments/${id}" --json "$req"
    [[ "$GH_API_STATUS" == 200 ]] || { _pr_comment_fail "Updating the comment of pull request #${CTX_PR_ID}"; return 0; }
    log_success "Updated the comment '${marker}' of pull request #${CTX_PR_ID}"
  elif [[ "$mode" == update-only ]]; then
    log_debug "No comment '${marker}' to update in pull request #${CTX_PR_ID}"
    return 0
  else
    gh_api POST "${PR_API}/issues/${CTX_PR_ID}/comments" --json "$req"
    [[ "$GH_API_STATUS" == 201 ]] || { _pr_comment_fail "Commenting on pull request #${CTX_PR_ID}"; return 0; }
    log_success "Commented on pull request #${CTX_PR_ID}"
  fi
  report_set comment_url "$(jq -r '.html_url // empty' "$GH_API_BODY")"
}

# _pr_comment_fail ACTION : a pull request from a fork only gets a read-only
# token, so there the comment is skipped with a warning; elsewhere it fails.
_pr_comment_fail() {
  if [[ "$GH_API_STATUS" == 403 ]] && pr_from_fork; then
    log_warn "${1}: not allowed (HTTP 403). Pull requests from forks get a read-only token: no comment."
    report_set skipped "pull request from a fork"
    return 0
  fi
  gh_api_fail "$1" "The job needs 'permissions: pull-requests: write'."
}

# pr_approvers : logins whose last review (approve, request changes or
# dismissed; comments do not count) approves the pull request. Needs pr_github.
pr_approvers() {
  local reviews
  reviews="$(tmp_file)"
  gh_api_pages "${PR_API}/pulls/${CTX_PR_ID}/reviews" > "$reviews" \
    || gh_api_fail "Reading the reviews of pull request #${CTX_PR_ID}" "The job needs 'permissions: pull-requests: read'."
  jq -rs '
    map(select(.state == "APPROVED" or .state == "CHANGES_REQUESTED" or .state == "DISMISSED"))
    | group_by(.user.login | ascii_downcase)
    | map(sort_by(.submitted_at // "") | last)
    | map(select(.state == "APPROVED") | .user.login)
    | .[]' "$reviews"
}

# pr_team_members ORG/TEAM : logins of the members of the team, read with
# CICD_APPROVALS_TOKEN (read:org: GITHUB_TOKEN cannot read teams).
pr_team_members() {
  local team="$1" members
  require_value "CICD_APPROVALS_TOKEN (token with read:org to read the members of ${team})" "${CICD_APPROVALS_TOKEN:-}"
  gh_api_init "$CICD_APPROVALS_TOKEN"
  members="$(tmp_file)"
  gh_api_pages "$(gh_api_base)/orgs/${team%%/*}/teams/${team#*/}/members" > "$members" \
    || gh_api_fail "Reading the members of ${team}" "CICD_APPROVALS_TOKEN needs read:org on ${team%%/*}."
  jq -r '.login' "$members"
}
