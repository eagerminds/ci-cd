# shellcheck shell=bash
# -----------------------------------------------------------------------------
# tech.sh - technology detection, adapter dispatch and artifact helpers.
#
# Each adapter in lib/tech/<name>.sh implements (all optional except detect):
#   tech_<name>_detect                  return 0 when the project matches
#   tech_<name>_version_source          "descriptor" or "tag"
#   tech_<name>_version_get / _set V    read / write the descriptor version
#   tech_<name>_dev_suffix              default development suffix (-SNAPSHOT)
#   tech_<name>_build / _test / _package / _sonar
#   tech_<name>_publish_codeartifact REPOSITORY
#   tech_<name>_ca_resolution           configure dependency resolution
#
# Adding a technology = adding one adapter file; operations do not change.
# -----------------------------------------------------------------------------

[[ -n "${_CICD_TECH_LOADED:-}" ]] && return 0
_CICD_TECH_LOADED=1

# Detection order matters: more specific descriptors first, generic last.
readonly CICD_TECHS="maven gradle dotnet swift node php python make generic"

for _f in "$CICD_HOME"/lib/tech/*.sh; do
  # shellcheck disable=SC1090
  source "$_f"
done
unset _f

# tech_detect : sets CICD_TECH_DETECTED (CICD_TECH forces a technology).
tech_detect() {
  [[ -n "${CICD_TECH_DETECTED:-}" ]] && return 0
  local t
  if [[ -n "${CICD_TECH:-}" ]]; then
    validate_enum "--tech / CICD_TECH" "$CICD_TECH" "${CICD_TECHS// /|}"
    t="$CICD_TECH"
  else
    for t in $CICD_TECHS; do
      "tech_${t}_detect" && break
    done
  fi
  CICD_TECH_DETECTED="$t"
  export CICD_TECH_DETECTED
  log_debug "Technology: ${t}"
}

tech_supports() { declare -F "tech_${CICD_TECH_DETECTED}_$1" >/dev/null; }

# tech_call ACTION [ARGS...]
tech_call() {
  local action="$1"
  shift
  tech_detect
  tech_supports "$action" \
    || die_pre "Operation '${action//_/ }' is not supported for technology '${CICD_TECH_DETECTED}'."
  "tech_${CICD_TECH_DETECTED}_${action}" "$@"
}

# tech_dev_suffix : CICD_DEV_SUFFIX overrides the technology convention.
tech_dev_suffix() {
  if [[ -n "${CICD_DEV_SUFFIX+x}" ]]; then printf '%s' "$CICD_DEV_SUFFIX"; return; fi
  if tech_supports dev_suffix; then tech_call dev_suffix; fi
}

# tech_prepare : per-operation setup shared by build/test/package/sonar.
tech_prepare() {
  tech_detect
  if ca_resolution_enabled && tech_supports ca_resolution; then
    log_info "Resolving dependencies from CodeArtifact repository ${CICD_CODEARTIFACT_REPOSITORY}"
    tech_call ca_resolution
  fi
}

# tech_op ACTION : run the custom command (--command / CICD_<ACTION>_COMMAND)
# or the technology adapter with extra arguments (--args / CICD_<ACTION>_ARGS).
tech_op() {
  local action="$1" upper cmd
  upper="${1^^}"
  cmd="$(opt command "CICD_${upper}_COMMAND")"
  tech_prepare
  report_set technology "$CICD_TECH_DETECTED"
  if [[ -n "$cmd" ]]; then
    log_info "Running custom ${action} command"
    run bash -c "$cmd"
  else
    local -a extra=()
    mapfile -t extra < <(split_args "$(opt args "CICD_${upper}_ARGS")")
    log_info "Technology: ${CICD_TECH_DETECTED}"
    tech_call "$action" "${extra[@]}"
  fi
}

# split_args STRING : prints words (no shell evaluation) for array building.
split_args() {
  local -a words=()
  read -ra words <<< "${1:-}"
  ((${#words[@]})) && printf '%s\n' "${words[@]}"
  return 0
}

# install_once KEY CMD... : run a dependency install once per step.
install_once() {
  local key="$1" marker
  shift
  marker="$CICD_STATE_DIR/.installed-${key}"
  if [[ -f "$marker" ]]; then
    log_info "Dependencies already installed in this step (${key})"
    return 0
  fi
  "$@"
  mkdir -p "$CICD_STATE_DIR"
  touch "$marker"
}

file_hash() {
  local f
  for f in "$@"; do
    if [[ -f "$f" ]]; then cat "$f"; fi
  done | { if has_cmd sha256sum; then sha256sum; else shasum -a 256; fi; } | cut -c1-12
}

# --- artifacts ---------------------------------------------------------------
# artifacts_add TYPE FILE... : copy files to .cicd/artifacts and record them
# in .cicd/artifacts/MANIFEST (type, path, sha256).
artifacts_add() {
  local type="$1" f dest sha
  shift
  mkdir -p "$CICD_ARTIFACTS_DIR"
  for f in "$@"; do
    dest="$CICD_ARTIFACTS_DIR/$(basename "$f")"
    [[ "$(cd "$(dirname "$f")" && pwd)/$(basename "$f")" == "$dest" ]] || cp -R "$f" "$dest"
    sha="-"
    [[ -f "$dest" ]] && sha="$( (sha256sum "$dest" 2>/dev/null || shasum -a 256 "$dest") | awk '{print $1}')"
    printf '%s\t%s\t%s\n' "$type" "${dest#"$CICD_WORKDIR"/}" "$sha" >> "$CICD_ARTIFACTS_DIR/MANIFEST"
    log_success "Artifact: ${dest#"$CICD_WORKDIR"/}"
    report_set "artifact.$(basename "$f")" "$sha"
  done
}

# zip_dir SOURCE_DIR OUTPUT_ZIP [EXCLUDE_PATTERN...]
zip_dir() {
  local src="$1" out="$2" abs_out
  shift 2
  require_cmd zip
  mkdir -p "$(dirname "$out")"
  abs_out="$(cd "$(dirname "$out")" && pwd)/$(basename "$out")"
  rm -f "$abs_out"
  local -a ex=(-x '.git/*' -x '.cicd/*')
  local p
  for p in "$@"; do ex+=(-x "$p"); done
  (cd "$src" && run zip -qr -y "$abs_out" . "${ex[@]}")
}

# find_java_archives DIR_NAME : jars/wars under */DIR_NAME (target, build/libs).
find_java_archives() {
  find . -maxdepth 5 -type f -path "*/$1/*" \( -name '*.jar' -o -name '*.war' -o -name '*.ear' \) \
    ! -path './.cicd/*' ! -path '*/node_modules/*' \
    ! -name '*-sources.jar' ! -name '*-javadoc.jar' ! -name '*-tests.jar' \
    ! -name '*-test-fixtures.jar' ! -name 'original-*' ! -name '*-plain.jar' \
    2>/dev/null | sort
}
