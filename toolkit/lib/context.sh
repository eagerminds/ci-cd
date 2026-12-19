# shellcheck shell=bash
# -----------------------------------------------------------------------------
# context.sh - execution context (CI provider metadata), traceability banner and
# JSON execution reports written to .cicd/reports/.
# -----------------------------------------------------------------------------

[[ -n "${_CICD_CONTEXT_LOADED:-}" ]] && return 0
_CICD_CONTEXT_LOADED=1

_REPORT_KEYS=()
_REPORT_VALUES=()

# Providers: one adapter per CI (lib/providers/<name>.sh). Each one defines
#   provider_<name>_detect        returns 0 when running in that CI
#   provider_<name>_context       sets CTX_ROOT and the CTX_* variables below
#   provider_<name>_oidc_token A  prints an OIDC token for audience A (or fails)
#   provider_<name>_oidc_hint     how to make OIDC available
#   provider_<name>_summary MD    appends Markdown to the summary of the run
# CICD_PROVIDER forces one; otherwise the first detected, local last.
readonly CICD_PROVIDERS="github local"
for _p in $CICD_PROVIDERS; do
  # shellcheck disable=SC1090
  source "$CICD_HOME/lib/providers/${_p}.sh"
done
unset _p

ctx_provider() {
  local p
  if [[ -n "${CICD_PROVIDER:-}" ]]; then
    validate_enum "CICD_PROVIDER" "$CICD_PROVIDER" "${CICD_PROVIDERS// /|}"
    printf '%s' "$CICD_PROVIDER"
    return
  fi
  for p in $CICD_PROVIDERS; do
    if "provider_${p}_detect"; then printf '%s' "$p"; return; fi
  done
}

# provider_call FUNCTION [ARGS...] : calls the function of the current provider.
provider_call() {
  local fn="$1"
  shift
  "provider_${CTX_PROVIDER:-$(ctx_provider)}_${fn}" "$@"
}

# ctx_init : resolve the CI context and the project directory.
#   CTX_PROVIDER CTX_CI CTX_ROOT CTX_REPO (owner/name) CTX_OWNER CTX_REPO_SLUG
#   CTX_REPO_URL CTX_COMMIT CTX_SHORT_SHA CTX_BRANCH CTX_TAG CTX_PR_ID
#   CTX_PR_DEST CTX_DEFAULT_BRANCH (empty when unknown) CTX_BUILD_NUMBER CTX_RUN_ID CTX_RUN_ATTEMPT CTX_ACTOR
#   CTX_PIPELINE_URL CTX_ENVIRONMENT
ctx_init() {
  CTX_PROVIDER="$(ctx_provider)"
  CICD_WORKDIR="$PWD"
  "provider_${CTX_PROVIDER}_context"

  local project_dir="${CICD_PROJECT_DIR:-.}"
  [[ "$project_dir" = /* ]] || project_dir="$CTX_ROOT/$project_dir"
  [[ -d "$project_dir" ]] || die_pre "Project directory not found: ${project_dir}"
  cd "$project_dir" || die_pre "Cannot enter project directory: ${project_dir}"

  CICD_WORKDIR="$PWD"
  CICD_STATE_DIR="${CICD_STATE_DIR:-$CICD_WORKDIR/.cicd}"
  CICD_ARTIFACTS_DIR="$CICD_STATE_DIR/artifacts"
  CICD_REPORTS_DIR="$CICD_STATE_DIR/reports"

  [[ -n "$CTX_COMMIT" ]] || CTX_COMMIT=0000000000000000000000000000000000000000
  CTX_SHORT_SHA="${CTX_COMMIT:0:7}"
  CTX_ENVIRONMENT="${CICD_ENVIRONMENT:-}"
  export CICD_WORKDIR CICD_STATE_DIR CICD_ARTIFACTS_DIR CICD_REPORTS_DIR
}

ctx_ref() {
  if [[ -n "$CTX_TAG" ]]; then echo "tag ${CTX_TAG}"
  elif [[ -n "$CTX_PR_ID" ]]; then echo "PR #${CTX_PR_ID} (${CTX_BRANCH} -> ${CTX_PR_DEST})"
  else echo "branch ${CTX_BRANCH:-?}"
  fi
}

ctx_banner() {
  local title="cicd ${CICD_OP}${CICD_TARGET:+ ${CICD_TARGET}}"
  {
    printf '%s\n' "${C_BOLD}${C_CYAN}┌─ ${title}${C_RESET}"
    printf '%s %-12s %s\n' "${C_CYAN}│${C_RESET}" "toolkit" "v${CICD_VERSION_TOOLKIT}"
    printf '%s %-12s %s\n' "${C_CYAN}│${C_RESET}" "repository" "$CTX_REPO"
    printf '%s %-12s %s\n' "${C_CYAN}│${C_RESET}" "ref" "$(ctx_ref)"
    printf '%s %-12s %s\n' "${C_CYAN}│${C_RESET}" "commit" "$CTX_COMMIT"
    printf '%s %-12s %s\n' "${C_CYAN}│${C_RESET}" "build" "#${CTX_BUILD_NUMBER}"
    [[ -n "$CTX_ENVIRONMENT" ]] && printf '%s %-12s %s\n' "${C_CYAN}│${C_RESET}" "environment" "$CTX_ENVIRONMENT"
    [[ "$CICD_WORKDIR" != "$CTX_ROOT" ]] && printf '%s %-12s %s\n' "${C_CYAN}│${C_RESET}" "project dir" "$CICD_WORKDIR"
    is_dry_run && printf '%s %-12s %s\n' "${C_CYAN}│${C_RESET}" "mode" "${C_YELLOW}DRY-RUN (no external changes)${C_RESET}"
    printf '%s\n' "${C_CYAN}└─${C_RESET}"
  } >&2
}

# op_begin [TARGET] : called by operations once parameters are parsed.
op_begin() {
  CICD_TARGET="${1:-}"
  if [[ -n "${OPT_PROJECT_DIR:-}" ]]; then export CICD_PROJECT_DIR="$OPT_PROJECT_DIR"; fi
  ctx_init
  if [[ "${OP_BANNER:-true}" == true ]]; then ctx_banner; fi
  return 0
}

# relpath PATH : PATH relative to the project directory (for readable logs).
relpath() { printf '%s' "${1#"$CICD_WORKDIR"/}"; }

# --- execution report --------------------------------------------------------
# report_set KEY VALUE : add an operation-specific detail to the report.
report_set() {
  _REPORT_KEYS+=("$1")
  _REPORT_VALUES+=("$(redact "$2")")
}

json_escape() {
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  s="${s//$'\n'/\\n}"
  s="${s//$'\r'/\\r}"
  s="${s//$'\t'/\\t}"
  printf '%s' "$s"
}

_jfield() { printf '  "%s": "%s"' "$1" "$(json_escape "$(redact "$2")")"; }

# report_write STATUS EXIT_CODE
report_write() {
  local status="$1" code="$2" file i
  mkdir -p "$CICD_REPORTS_DIR" 2>/dev/null || return 0
  file="$CICD_REPORTS_DIR/$(date -u +%Y%m%dT%H%M%SZ)-${CICD_OP}${CICD_TARGET:+-$CICD_TARGET}.json"
  {
    printf '{\n'
    _jfield operation "$CICD_OP"; printf ',\n'
    _jfield target "${CICD_TARGET:-}"; printf ',\n'
    _jfield status "$status"; printf ',\n'
    printf '  "exit_code": %d,\n' "$code"
    printf '  "duration_seconds": %d,\n' "$(( $(date +%s) - CICD_STARTED_EPOCH ))"
    _jfield started_at "$CICD_STARTED_AT"; printf ',\n'
    _jfield finished_at "$(date -u +%Y-%m-%dT%H:%M:%SZ)"; printf ',\n'
    _jfield toolkit_version "$CICD_VERSION_TOOLKIT"; printf ',\n'
    _jfield dry_run "$(is_dry_run && echo true || echo false)"; printf ',\n'
    _jfield repository "$CTX_REPO"; printf ',\n'
    _jfield commit "$CTX_COMMIT"; printf ',\n'
    _jfield branch "$CTX_BRANCH"; printf ',\n'
    _jfield tag "$CTX_TAG"; printf ',\n'
    _jfield pull_request "$CTX_PR_ID"; printf ',\n'
    _jfield build_number "$CTX_BUILD_NUMBER"; printf ',\n'
    _jfield provider "$CTX_PROVIDER"; printf ',\n'
    _jfield run_id "$CTX_RUN_ID"; printf ',\n'
    _jfield run_attempt "$CTX_RUN_ATTEMPT"; printf ',\n'
    _jfield pipeline_url "$CTX_PIPELINE_URL"; printf ',\n'
    _jfield triggered_by "$CTX_ACTOR"; printf ',\n'
    _jfield environment "$CTX_ENVIRONMENT"; printf ',\n'
    printf '  "details": {'
    for i in "${!_REPORT_KEYS[@]}"; do
      (( i > 0 )) && printf ','
      printf '\n    "%s": "%s"' "$(json_escape "${_REPORT_KEYS[$i]}")" "$(json_escape "${_REPORT_VALUES[$i]}")"
    done
    (( ${#_REPORT_KEYS[@]} > 0 )) && printf '\n  '
    printf '}\n}\n'
  } > "$file" 2>/dev/null || true
  CICD_REPORT_FILE="$file"
}

# state_write NAME KEY=VALUE... : persist values (e.g. image name) in
# .cicd/NAME.env so later operations/steps can reuse them.
state_write() {
  local name="$1" kv
  shift
  mkdir -p "$CICD_STATE_DIR"
  : > "$CICD_STATE_DIR/${name}.env"
  for kv in "$@"; do
    printf '%s=%q\n' "${kv%%=*}" "${kv#*=}" >> "$CICD_STATE_DIR/${name}.env"
  done
}

# state_read NAME : source .cicd/NAME.env if present (returns 1 otherwise).
state_read() {
  local f="$CICD_STATE_DIR/${1}.env"
  [[ -f "$f" ]] || return 1
  # shellcheck disable=SC1090
  source "$f"
}
