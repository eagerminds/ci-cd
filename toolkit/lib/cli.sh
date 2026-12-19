# shellcheck shell=bash
# -----------------------------------------------------------------------------
# cli.sh - option parsing and parameter validation.
#
# Every parameter can be given as a CLI flag (highest precedence), as an
# environment variable (e.g. a variable of the repository or environment) or
# fall back to a default:
#
#     cli_parse "cluster= namespace= set+ wait" "$@"
#     cluster="$(opt cluster CICD_EKS_CLUSTER)"
#
# Spec syntax: `name=` takes a value, `name+` takes a repeatable value
# (values joined by newlines), `name` is a boolean flag (`--name` or
# `--name=false`). Flags are stored in OPT_<NAME> variables.
# -----------------------------------------------------------------------------

[[ -n "${_CICD_CLI_LOADED:-}" ]] && return 0
_CICD_CLI_LOADED=1

# Options accepted by every operation.
readonly CLI_COMMON_SPEC="dry-run debug tech= project-dir="

_optvar() {
  local v="${1//-/_}"
  printf 'OPT_%s' "${v^^}"
}

# cli_parse SPEC ARGS... : parses ARGS, sets OPT_* and CLI_ARGS (positionals).
cli_parse() {
  local spec="$1 $CLI_COMMON_SPEC" s
  shift
  local -A kinds=()
  for s in $spec; do
    case "$s" in
      *=) kinds["${s%=}"]=value ;;
      *+) kinds["${s%+}"]=multi ;;
      *) kinds["$s"]=flag ;;
    esac
  done

  CLI_ARGS=()
  CLI_HELP=""
  local key val hasval kind var
  while (($#)); do
    case "$1" in
      --) shift; CLI_ARGS+=("$@"); break ;;
      -h|--help) CLI_HELP=1; shift ;;
      --*)
        key="${1#--}" val="" hasval=0
        if [[ "$key" == *=* ]]; then val="${key#*=}"; key="${key%%=*}"; hasval=1; fi
        kind="${kinds[$key]:-}"
        [[ -n "$kind" ]] || die_usage "Unknown option: --${key}"
        var="$(_optvar "$key")"
        case "$kind" in
          flag)
            if (( hasval )); then
              is_bool "$val" || die_usage "Option --${key} expects true or false, got '${val}'"
            else
              val=true
            fi
            printf -v "$var" '%s' "$val"
            ;;
          value|multi)
            if (( ! hasval )); then
              (( $# >= 2 )) || die_usage "Option --${key} requires a value"
              val="$2"
              shift
            fi
            if [[ "$kind" == multi && -n "${!var:-}" ]]; then
              printf -v "$var" '%s\n%s' "${!var}" "$val"
            else
              printf -v "$var" '%s' "$val"
            fi
            ;;
        esac
        shift
        ;;
      -*) die_usage "Unknown option: $1" ;;
      *) CLI_ARGS+=("$1"); shift ;;
    esac
  done

  # Common options
  if [[ -n "${OPT_DRY_RUN:-}" ]]; then export CICD_DRY_RUN="$OPT_DRY_RUN"; fi
  if [[ -n "${OPT_DEBUG:-}" ]]; then export CICD_DEBUG="$OPT_DEBUG"; fi
  if [[ -n "${OPT_TECH:-}" ]]; then export CICD_TECH="$OPT_TECH"; fi
  return 0
}

# cli_init SPEC ARGS... : cli_parse + print `usage` and exit on --help.
cli_init() {
  cli_parse "$@"
  if [[ -n "$CLI_HELP" ]]; then
    usage
    exit 0
  fi
}

# opt NAME [ENV_VAR] [DEFAULT] : resolved value (--name > $ENV_VAR > DEFAULT).
opt() {
  local var env="${2:-}" def="${3:-}"
  var="$(_optvar "$1")"
  if [[ -n "${!var+x}" ]]; then
    printf '%s' "${!var}"
  elif [[ -n "$env" && -n "${!env:-}" ]]; then
    printf '%s' "${!env}"
  else
    printf '%s' "$def"
  fi
}

# opt_bool NAME [ENV_VAR] [DEFAULT] : resolved boolean as "true"/"false".
opt_bool() {
  local v
  v="$(opt "$@")"
  [[ -z "$v" ]] && v=false
  is_bool "$v" || die_usage "Parameter --$1${2:+ / $2} must be true or false, got '${v}'"
  if is_true "$v"; then echo true; else echo false; fi
}

# opt_list NAME [ENV_VAR] : split repeatable values (newlines) and, for the env
# var, whitespace-separated values. Prints one item per line.
opt_list() {
  local var env="${2:-}"
  var="$(_optvar "$1")"
  if [[ -n "${!var+x}" ]]; then
    printf '%s\n' "${!var}"
  elif [[ -n "$env" && -n "${!env:-}" ]]; then
    # shellcheck disable=SC2086
    printf '%s\n' ${!env}
  fi
}

# positional INDEX LABEL : CLI_ARGS[INDEX] or die.
positional() {
  local idx="$1" label="$2"
  [[ -n "${CLI_ARGS[$idx]:-}" ]] || die_usage "Missing argument: <${label}>"
  printf '%s' "${CLI_ARGS[$idx]}"
}

# --- validation --------------------------------------------------------------
# All validators take a human label first (e.g. "--cluster / CICD_EKS_CLUSTER").

require_value() {
  [[ -n "$2" ]] || die_usage "Missing required parameter: $1"
}

validate_enum() {
  local label="$1" value="$2" allowed="$3" a
  for a in ${allowed//|/ }; do
    [[ "$value" == "$a" ]] && return 0
  done
  die_usage "Invalid value '${value}' for ${label}. Allowed: ${allowed//|/, }"
}

validate_regex() {
  local label="$1" value="$2" regex="$3" what="${4:-}"
  [[ "$value" =~ $regex ]] || die_usage "Invalid value '${value}' for ${label}${what:+ (expected ${what})}"
}

validate_duration() {
  validate_regex "$1" "$2" '^[0-9]+[smh]?$' 'a duration such as 300, 300s, 10m or 1h'
}

validate_s3_uri() {
  validate_regex "$1" "$2" '^s3://[a-z0-9][a-z0-9.-]{1,61}[a-z0-9](/.*)?$' 's3://bucket[/prefix]'
}

validate_name() {
  # Generic resource name: letters, digits, dot, dash, underscore, slash.
  validate_regex "$1" "$2" '^[A-Za-z0-9][A-Za-z0-9._/-]{0,254}$' 'a valid resource name'
}

validate_file() {
  [[ -f "$2" ]] || die_pre "File not found for $1: $2"
}

validate_dir() {
  [[ -d "$2" ]] || die_pre "Directory not found for $1: $2"
}
