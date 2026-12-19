# shellcheck shell=bash
# -----------------------------------------------------------------------------
# core.sh - logging, error handling, secret masking and command execution.
#
# Every operation runs with `set -Eeuo pipefail`. Errors are reported with the
# failing command and location; secrets registered with `mask` are redacted
# from every log line, printed command and report.
# -----------------------------------------------------------------------------

[[ -n "${_CICD_CORE_LOADED:-}" ]] && return 0
_CICD_CORE_LOADED=1

# Exit codes (documented in docs/troubleshooting.md)
readonly E_FAILURE=1       # an external command or operation step failed
readonly E_USAGE=2         # invalid or missing parameters
readonly E_PRECONDITION=3  # environment/precondition not met (tool, file, branch...)

_CICD_SECRETS=()
_CICD_TMP_FILES=()
_CICD_TMP_ROOT=""
_CICD_EXIT_HOOKS=()

# --- colors ------------------------------------------------------------------
_color_init() {
  local mode="${CICD_COLOR:-auto}"
  if [[ -n "${NO_COLOR:-}" || "$mode" == "never" ]]; then
    mode=never
  elif [[ "$mode" == "auto" ]]; then
    if [[ -t 2 || "${GITHUB_ACTIONS:-}" == true ]]; then mode=always; else mode=never; fi
  fi
  if [[ "$mode" == "always" ]]; then
    C_RESET=$'\e[0m' C_BOLD=$'\e[1m' C_DIM=$'\e[2m'
    C_RED=$'\e[31m' C_GREEN=$'\e[32m' C_YELLOW=$'\e[33m' C_BLUE=$'\e[34m' C_CYAN=$'\e[36m'
  else
    C_RESET='' C_BOLD='' C_DIM='' C_RED='' C_GREEN='' C_YELLOW='' C_BLUE='' C_CYAN=''
  fi
}
_color_init

# --- secret masking ----------------------------------------------------------
# mask VALUE... : register values that must never appear in logs or reports.
mask() {
  local v
  for v in "$@"; do
    [[ ${#v} -ge 4 ]] && _CICD_SECRETS+=("$v")
  done
  return 0
}

# redact TEXT : print TEXT with every registered secret replaced by ****.
redact() {
  local s="$1" sec
  for sec in "${_CICD_SECRETS[@]}"; do
    s="${s//"$sec"/****}"
  done
  printf '%s' "$s"
}

# --- logging (always to stderr; stdout is reserved for machine output) --------
_ts() { date -u +%H:%M:%S; }

log_info()    { printf '%s %s\n' "${C_DIM}$(_ts)${C_RESET}" "$(redact "$*")" >&2; }
log_success() { printf '%s %s\n' "${C_DIM}$(_ts)${C_RESET}" "${C_GREEN}$(redact "$*")${C_RESET}" >&2; }
log_warn()    { printf '%s %s %s\n' "${C_DIM}$(_ts)${C_RESET}" "${C_YELLOW}WARN${C_RESET}" "$(redact "$*")" >&2; }
log_error()   { printf '%s %s %s\n' "${C_DIM}$(_ts)${C_RESET}" "${C_RED}${C_BOLD}ERROR${C_RESET}" "$(redact "$*")" >&2; }
log_section() { printf '\n%s\n' "${C_BOLD}${C_BLUE}==> $(redact "$*")${C_RESET}" >&2; }
log_debug() {
  if is_true "${CICD_DEBUG:-false}"; then
    printf '%s %s %s\n' "${C_DIM}$(_ts)" "DEBUG" "$(redact "$*")${C_RESET}" >&2
  fi
  return 0
}

# --- errors ------------------------------------------------------------------
# die [CODE] MESSAGE
die() {
  local code=$E_FAILURE
  if [[ "${1:-}" =~ ^[0-9]+$ ]]; then code=$1; shift; fi
  log_error "$*"
  exit "$code"
}
die_usage() {
  log_error "$*"
  [[ -n "${CICD_OP:-}" ]] && log_info "Run 'cicd ${CICD_OP} --help' for the list of parameters."
  exit "$E_USAGE"
}
die_pre() { die "$E_PRECONDITION" "$@"; }

_on_err() {
  local code=$? cmd="$BASH_COMMAND"
  local src="${BASH_SOURCE[1]:-?}" line="${BASH_LINENO[0]:-?}"
  # `exit` inside die/die_usage already logged the cause.
  [[ "$cmd" == exit* ]] && return 0
  log_error "Command failed (exit ${code}) at ${src##*/}:${line}: ${cmd}"
}

# --- helpers -----------------------------------------------------------------
is_true() {
  case "${1:-}" in
    [Tt][Rr][Uu][Ee]|[Yy][Ee][Ss]|1|[Oo][Nn]) return 0 ;;
    *) return 1 ;;
  esac
}

is_bool() {
  case "${1:-}" in
    [Tt][Rr][Uu][Ee]|[Ff][Aa][Ll][Ss][Ee]|[Yy][Ee][Ss]|[Nn][Oo]|1|0|[Oo][Nn]|[Oo][Ff][Ff]) return 0 ;;
    *) return 1 ;;
  esac
}

is_dry_run() { is_true "${CICD_DRY_RUN:-false}"; }

has_cmd() { command -v "$1" >/dev/null 2>&1; }

# require_cmd BINARY [HINT]
require_cmd() {
  has_cmd "$1" || die_pre "Required tool '$1' is not available in this image.${2:+ $2}"
}

# tmp_init : private directory of this run for the temporary files, removed
# at exit with everything inside, including the files created in command
# substitutions (`f="$(tmp_file)"`), whose registration is lost in the subshell.
tmp_init() {
  [[ -n "$_CICD_TMP_ROOT" ]] && return 0
  _CICD_TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/cicd-run.XXXXXX")"
  chmod 700 "$_CICD_TMP_ROOT"
  _CICD_TMP_FILES+=("$_CICD_TMP_ROOT")
}

# tmp_file [SUFFIX] : create a private temp file removed at exit.
tmp_file() {
  local f
  f="$(mktemp "${_CICD_TMP_ROOT:-${TMPDIR:-/tmp}}/cicd.XXXXXX")"
  chmod 600 "$f"
  if [[ -n "${1:-}" ]]; then mv "$f" "$f$1"; f="$f$1"; fi
  _CICD_TMP_FILES+=("$f")
  printf '%s' "$f"
}

tmp_dir() {
  local d
  d="$(mktemp -d "${_CICD_TMP_ROOT:-${TMPDIR:-/tmp}}/cicd.XXXXXX")"
  _CICD_TMP_FILES+=("$d")
  printf '%s' "$d"
}

# at_exit FUNCTION : run FUNCTION at exit, before the temporary files are
# removed (e.g. delete a keychain). Call it from the main shell, not in $(...).
at_exit() { _CICD_EXIT_HOOKS+=("$1"); }

cleanup_tmp() {
  local f
  for f in "${_CICD_EXIT_HOOKS[@]}"; do "$f" || true; done
  _CICD_EXIT_HOOKS=()
  for f in "${_CICD_TMP_FILES[@]}"; do rm -rf "$f" 2>/dev/null || true; done
  _CICD_TMP_FILES=()
}

# sed_inplace EXPR FILE : portable in-place sed (GNU and BSD).
sed_inplace() {
  sed -i.cicdbak -E "$1" "$2" && rm -f "$2.cicdbak"
}

# duration_to_seconds 90 | 90s | 10m | 1h
duration_to_seconds() {
  local d="$1"
  [[ "$d" =~ ^([0-9]+)([smh]?)$ ]] || die_usage "Invalid duration '$d' (expected e.g. 300, 300s, 10m, 1h)"
  local n="${BASH_REMATCH[1]}" u="${BASH_REMATCH[2]}"
  case "$u" in
    m) echo $((n * 60)) ;;
    h) echo $((n * 3600)) ;;
    *) echo "$n" ;;
  esac
}

# --- command execution -------------------------------------------------------
_fmt_cmd() {
  local out="" a
  for a in "$@"; do
    a="$(redact "$a")"
    if [[ -z "$a" || "$a" =~ [[:space:]\'\"\$\`\\\;\&\|\<\>\(\)\*\?] ]]; then
      out+=" $(printf '%q' "$a")"
    else
      out+=" $a"
    fi
  done
  printf '%s' "${out# }"
}

log_cmd() { printf '%s %s\n' "${C_DIM}$(_ts) ${C_CYAN}\$${C_RESET}" "$(_fmt_cmd "$@")" >&2; }

# run CMD... : print (masked) and execute.
run() {
  log_cmd "$@"
  "$@"
}

# run_mut CMD... : like run, but skipped in dry-run mode. Use it for every
# command that changes external state (push, publish, deploy, tag...).
run_mut() {
  if is_dry_run; then
    printf '%s %s %s\n' "${C_DIM}$(_ts)${C_RESET}" "${C_YELLOW}[dry-run]${C_RESET}" "$(_fmt_cmd "$@")" >&2
    return 0
  fi
  run "$@"
}

# retry ATTEMPTS DELAY_SECONDS CMD... : retry transient failures.
retry() {
  local attempts="$1" delay="$2" n=1
  shift 2
  until "$@"; do
    if (( n >= attempts )); then
      log_error "Giving up after ${attempts} attempts: $(_fmt_cmd "$@")"
      return 1
    fi
    log_warn "Attempt ${n}/${attempts} failed, retrying in ${delay}s..."
    sleep "$delay"
    n=$((n + 1))
  done
}

# poll_until TIMEOUT_SECONDS INTERVAL_SECONDS FUNCTION [ARGS...]
#   FUNCTION returns 0 = done, 1 = keep waiting, 2+ = failed (stop now).
poll_until() {
  local timeout="$1" interval="$2" fn="$3" rc start now
  shift 3
  start=$(date +%s)
  while true; do
    rc=0
    "$fn" "$@" || rc=$?
    case "$rc" in
      0) return 0 ;;
      1) ;;
      *) return "$rc" ;;
    esac
    now=$(date +%s)
    if (( now - start >= timeout )); then
      log_error "Timed out after ${timeout}s waiting for: ${fn}"
      return 124
    fi
    sleep "$interval"
  done
}
