# shellcheck shell=bash
# cicd pr - helpers for pull request pipelines: a comment kept up to date and
# a check of the required approvals.

usage() {
  cat <<'EOF'
Usage: cicd pr <comment|approvals> [options]

Helpers for pull request pipelines (GitHub). Outside a pull request they do
nothing and say so. They call the GitHub API with GITHUB_TOKEN (the token of
the job, which the cicd action passes to the container).

cicd pr comment             Write the comment of this pipeline in the pull request, or update
                            it on later runs (needs 'permissions: pull-requests: write')
  --file PATH               Markdown body (required)                   [CICD_PR_COMMENT_FILE]
  --marker NAME             Tells this comment apart from the other comments of the
                            pipeline (default: cicd)                   [CICD_PR_COMMENT_MARKER]

cicd pr approvals           Fail unless every required reviewer approved the pull request
                            (needs 'permissions: pull-requests: read'). The last review of
                            each user counts; a team is satisfied by any of its members.
  --require LIST            Users and teams (org/team), separated by commas or spaces
                                                                       [CICD_PR_APPROVERS]
  --require-file PATH       JSON written by a previous step           [CICD_PR_APPROVERS_FILE]
                              {"required": true, "approvers": ["alice", "org/team"], "reason": "..."}
                            required false: nothing to check; no approvers: one approval
                            of anybody is enough.
  Teams are read with CICD_APPROVALS_TOKEN, a token with read:org (GITHUB_TOKEN cannot
  read the teams of an organization). CICD_APPROVED_BY (users or teams, separated by
  commas) replaces the reviews of the pull request, to try a policy locally.

Common: --project-dir, --dry-run, --debug
EOF
}

op_main() {
  local cmd="${1:-}"
  case "$cmd" in
    -h|--help|"") usage; [[ -n "$cmd" ]] && exit 0; exit "$E_USAGE" ;;
  esac
  shift
  case "$cmd" in
    comment) _pr_comment "$@" ;;
    approvals) _pr_approvals "$@" ;;
    *) die_usage "Unknown pr command '${cmd}' (allowed: comment, approvals)" ;;
  esac
}

# --- comment -----------------------------------------------------------------

_pr_comment() {
  cli_init "file= marker=" "$@"
  op_begin comment
  local file marker
  file="$(opt file CICD_PR_COMMENT_FILE)"
  require_value "--file / CICD_PR_COMMENT_FILE" "$file"
  validate_file "--file" "$file"
  marker="$(opt marker CICD_PR_COMMENT_MARKER cicd)"
  validate_regex "--marker / CICD_PR_COMMENT_MARKER" "$marker" '^[A-Za-z0-9._-]{1,64}$' 'letters, digits, dot, dash or underscore'
  report_set marker "$marker"
  [[ -n "$CTX_PR_ID" ]] || report_set skipped "not a pull request"
  pr_comment "$file" "$marker"
}

# --- approvals ---------------------------------------------------------------

_pr_approvals() {
  cli_init "require= require-file=" "$@"
  op_begin approvals
  local list file required=false reason="" entry
  local -a wanted=()
  list="$(opt require CICD_PR_APPROVERS)"
  file="$(opt require-file CICD_PR_APPROVERS_FILE)"
  [[ -n "$list" || -n "$file" ]] || die_usage "Missing required parameter: --require or --require-file"
  if [[ -n "$list" ]]; then
    required=true
    read -ra wanted <<< "${list//,/ }"
  fi
  if [[ -n "$file" ]]; then
    validate_file "--require-file" "$file"
    jq -e 'type == "object" and ((.approvers // []) | type == "array")' "$file" >/dev/null 2>&1 \
      || die_pre "--require-file must be a JSON object such as {\"required\": true, \"approvers\": [\"alice\", \"org/team\"]}: ${file}"
    [[ "$(jq -r 'if .required == false then "false" else "true" end' "$file")" == true ]] && required=true
    mapfile -t -O "${#wanted[@]}" wanted < <(jq -r '(.approvers // [])[] | strings' "$file")
    reason="$(jq -r '.reason // empty | tostring' "$file")"
  fi
  local -A seen=()
  local -a approvers=()
  for entry in "${wanted[@]}"; do
    [[ -n "$entry" ]] || continue
    validate_regex "approver" "$entry" '^[A-Za-z0-9][A-Za-z0-9-]*(/[A-Za-z0-9._-]+)?$' 'a user or org/team'
    [[ -n "${seen[${entry,,}]:-}" ]] && continue
    seen[${entry,,}]=1
    approvers+=("$entry")
  done
  report_set required "$required"
  report_set required_approvers "${approvers[*]}"
  if [[ "$required" != true ]]; then
    log_success "No approval required${reason:+ (${reason})}."
    return 0
  fi

  # Logins that approved, lower case.
  local -A approved=()
  local login
  if [[ -n "${CICD_APPROVED_BY:-}" ]]; then
    log_warn "CICD_APPROVED_BY replaces the reviews of the pull request: ${CICD_APPROVED_BY}"
    for login in ${CICD_APPROVED_BY//,/ }; do approved[${login,,}]=1; done
  elif [[ -z "$CTX_PR_ID" ]]; then
    log_info "Not a pull request pipeline: approvals are checked in pull requests."
    report_set skipped "not a pull request"
    return 0
  else
    pr_github
    while IFS= read -r login; do
      [[ -n "$login" ]] && approved[${login,,}]=1
    done < <(pr_approvers)
  fi
  report_set approved_by "${!approved[*]}"

  local -a missing=()
  if ((${#approvers[@]} == 0)); then
    ((${#approved[@]} > 0)) || missing+=("anybody")
  else
    for entry in "${approvers[@]}"; do
      [[ -n "${approved[${entry,,}]:-}" ]] && continue
      if [[ "$entry" == */* ]] && _pr_team_approved "$entry" approved; then continue; fi
      missing+=("$entry")
    done
  fi

  local who
  who="$(printf '%s\n' "${!approved[@]}" | sort | paste -sd, - | sed 's/,/, /g')"
  if ((${#missing[@]})); then
    report_set missing "${missing[*]}"
    provider_call summary "- ⛔ Approvals: missing ${missing[*]}${reason:+ (${reason})}"
    if [[ "${missing[0]}" == anybody ]]; then
      die "The pull request needs an approval${reason:+ (${reason})} and has none."
    fi
    die "The pull request needs the approval of $(printf '%s\n' "${missing[@]}" | paste -sd, - | sed 's/,/, /g')${reason:+ (${reason})}. Approve it as, or as a member of, each of them${who:+ (approved by: ${who})}."
  fi
  provider_call summary "- ✅ Approvals: ${who}"
  log_success "Approved by ${who}."
}

# _pr_team_approved ORG/TEAM APPROVED_MAP : true when a member of the team is
# in APPROVED_MAP (an associative array of lower-case logins).
_pr_team_approved() {
  local team="$1" member members
  local -n _approved="$2"
  ((${#_approved[@]})) || return 1
  # Not a process substitution: a failure must stop the operation.
  members="$(tmp_file)"
  pr_team_members "$team" > "$members"
  while IFS= read -r member; do
    [[ -n "${_approved[${member,,}]:-}" ]] && { log_info "${team}: approved by ${member}"; return 0; }
  done < "$members"
  return 1
}
