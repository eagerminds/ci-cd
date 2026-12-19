# shellcheck shell=bash
# -----------------------------------------------------------------------------
# version.sh - version arithmetic and the version model shared by all
# operations.
#
#   project version   version declared in the project descriptor (pom.xml,
#                     package.json, *.csproj...) or, for projects without one,
#                     the latest release tag.
#   release build     pipeline triggered by a release tag (v1.2.3). The
#                     artifact version is the tag version.
#   artifact version  version used for images/packages. Release builds use the
#                     release version; any other build gets a unique
#                     pre-release: <next-core>-dev.<build> (e.g. 1.4.1-dev.57),
#                     where <next-core> is the release it prepares. SemVer
#                     orders the builds by their number (dev.100 > dev.57).
#
# Versions are N(.N){0,3} with an optional -suffix, which covers SemVer, Maven
# (1.2-SNAPSHOT) and NuGet conventions.
# -----------------------------------------------------------------------------

[[ -n "${_CICD_VERSION_LOADED:-}" ]] && return 0
_CICD_VERSION_LOADED=1

readonly VERSION_RE='^([0-9]+(\.[0-9]+){0,3})(-([0-9A-Za-z][0-9A-Za-z.-]*))?$'

ver_valid() { [[ "$1" =~ $VERSION_RE ]]; }

# ver_core 1.2.3-SNAPSHOT -> 1.2.3
ver_core() {
  [[ "$1" =~ $VERSION_RE ]] || die_pre "Invalid version '$1'"
  printf '%s' "${BASH_REMATCH[1]}"
}

# ver_suffix 1.2.3-SNAPSHOT -> SNAPSHOT
ver_suffix() {
  [[ "$1" =~ $VERSION_RE ]] || die_pre "Invalid version '$1'"
  printf '%s' "${BASH_REMATCH[4]}"
}

ver_is_prerelease() { [[ -n "$(ver_suffix "$1")" ]]; }

# ver_bump VERSION major|minor|patch : bump the numeric core, keeping the
# number of components (1.2 patch -> 1.3, 1.2.3 minor -> 1.3.0).
ver_bump() {
  local core part="$2" idx i out=""
  core="$(ver_core "$1")"
  local -a nums
  IFS=. read -ra nums <<< "$core"
  case "$part" in
    major) idx=0 ;;
    minor) idx=1 ;;
    patch) idx=2 ;;
    *) die_usage "Invalid increment '${part}' (allowed: major, minor, patch)" ;;
  esac
  (( idx > ${#nums[@]} - 1 )) && idx=$(( ${#nums[@]} - 1 ))
  for i in "${!nums[@]}"; do
    if (( i == idx )); then nums[i]=$(( nums[i] + 1 ))
    elif (( i > idx )); then nums[i]=0
    fi
    out+="${out:+.}${nums[i]}"
  done
  printf '%s' "$out"
}

# ver_compare A B : prints -1, 0 or 1 comparing numeric cores.
ver_compare() {
  local -a a b
  IFS=. read -ra a <<< "$(ver_core "$1")"
  IFS=. read -ra b <<< "$(ver_core "$2")"
  local i n=$(( ${#a[@]} > ${#b[@]} ? ${#a[@]} : ${#b[@]} ))
  for (( i = 0; i < n; i++ )); do
    if (( ${a[i]:-0} > ${b[i]:-0} )); then echo 1; return; fi
    if (( ${a[i]:-0} < ${b[i]:-0} )); then echo -1; return; fi
  done
  echo 0
}

tag_prefix() { printf '%s' "${CICD_TAG_PREFIX-v}"; }

# release_tag_version TAG : version if TAG is a release tag, empty otherwise.
release_tag_version() {
  local tag="$1" prefix v
  prefix="$(tag_prefix)"
  [[ -n "$tag" && "$tag" == "$prefix"* ]] || return 0
  v="${tag#"$prefix"}"
  ver_valid "$v" && printf '%s' "$v"
  return 0
}

# latest_release_tag_version : highest release version among git tags.
latest_release_tag_version() {
  local prefix t v best=""
  prefix="$(tag_prefix)"
  git fetch --tags --quiet origin >/dev/null 2>&1 || true
  while IFS= read -r t; do
    v="${t#"$prefix"}"
    ver_valid "$v" || continue
    ver_is_prerelease "$v" && continue
    if [[ -z "$best" || "$(ver_compare "$v" "$best")" == 1 ]]; then best="$v"; fi
  done < <(git tag --list "${prefix}*" 2>/dev/null)
  printf '%s' "$best"
}

# _release_tag_missing VERSION : true only when origin answers and has no
# release tag for VERSION (nor the local repository). When origin cannot be
# queried, the version counts as released (the builds bump the patch).
_release_tag_missing() {
  local tag out
  tag="$(tag_prefix)$1"
  git rev-parse -q --verify "refs/tags/${tag}" >/dev/null 2>&1 && return 1
  out="$(git ls-remote --tags origin "refs/tags/${tag}" 2>/dev/null)" || return 1
  [[ -z "$out" ]]
}

# release_is_latest : true when the version of this release build is not
# lower than the highest release tag, so the moving channels (Docker
# `latest`, npm `latest`) may point to it; false for a hotfix of an older line.
release_is_latest() {
  local latest
  latest="$(latest_release_tag_version)"
  [[ -z "$latest" || "$(ver_compare "$CICD_ARTIFACT_VERSION" "$latest")" != -1 ]]
}

# version_resolve : computes and exports
#   CICD_PROJECT_VERSION, CICD_IS_RELEASE, CICD_ARTIFACT_VERSION, CICD_VERSION_SOURCE
# Honors CICD_VERSION as an explicit override of the artifact version.
version_resolve() {
  [[ -n "${_CICD_VERSION_RESOLVED:-}" ]] && return 0
  local project_version vsource tag_version

  # Reuse the version computed by a previous step of the same pipeline
  # (.cicd/version.env shared as artifact), so deploy steps running on the
  # base image do not need the project toolchain.
  if [[ -z "${CICD_VERSION:-}" ]] && state_read version 2>/dev/null \
      && [[ "${VERSION_COMMIT:-}" == "$CTX_COMMIT" && "${VERSION_BUILD:-}" == "$CTX_BUILD_NUMBER" ]]; then
    export CICD_PROJECT_VERSION CICD_ARTIFACT_VERSION CICD_IS_RELEASE CICD_VERSION_SOURCE
    _CICD_VERSION_RESOLVED=1
    log_debug "Version loaded from ${CICD_STATE_DIR}/version.env"
    return 0
  fi

  vsource="$(tech_call version_source)"
  if [[ "$vsource" == "descriptor" ]]; then
    project_version="$(tech_call version_get)"
  else
    project_version="$(latest_release_tag_version)"
    [[ -n "$project_version" ]] || project_version="0.0.0"
  fi
  ver_valid "$project_version" || die_pre "Unsupported project version '${project_version}' (expected N.N.N[-suffix])"

  tag_version="$(release_tag_version "$CTX_TAG")"
  CICD_IS_RELEASE=false
  if [[ -n "$tag_version" ]]; then
    CICD_IS_RELEASE=true
    if [[ "$vsource" == "descriptor" && "$project_version" != "$tag_version" ]] && ! is_true "${CICD_SKIP_VERSION_CHECK:-false}"; then
      die_pre "Release tag ${CTX_TAG} does not match the project version ${project_version}. Tags must be created with 'cicd release' (or set CICD_SKIP_VERSION_CHECK=true)."
    fi
  fi

  if [[ -n "${CICD_VERSION:-}" ]]; then
    ver_valid "$CICD_VERSION" || die_usage "Invalid CICD_VERSION '${CICD_VERSION}'"
    CICD_ARTIFACT_VERSION="$CICD_VERSION"
  elif [[ "$CICD_IS_RELEASE" == true ]]; then
    CICD_ARTIFACT_VERSION="$tag_version"
  else
    local next_core
    if ver_is_prerelease "$project_version"; then
      next_core="$(ver_core "$project_version")"
    elif [[ "$vsource" == descriptor ]] && _release_tag_missing "$project_version"; then
      # Final version declared in the descriptor and not released yet: the
      # builds prepare that release, as `cicd release` would publish it.
      next_core="$project_version"
    else
      next_core="$(ver_bump "$project_version" patch)"
    fi
    CICD_ARTIFACT_VERSION="${next_core}-dev.${CTX_BUILD_NUMBER}"
  fi

  CICD_PROJECT_VERSION="$project_version"
  CICD_VERSION_SOURCE="$vsource"
  _CICD_VERSION_RESOLVED=1
  export CICD_PROJECT_VERSION CICD_ARTIFACT_VERSION CICD_IS_RELEASE CICD_VERSION_SOURCE
  if [[ -z "${CICD_VERSION:-}" ]]; then
    state_write version "CICD_PROJECT_VERSION=${CICD_PROJECT_VERSION}" "CICD_ARTIFACT_VERSION=${CICD_ARTIFACT_VERSION}" \
      "CICD_IS_RELEASE=${CICD_IS_RELEASE}" "CICD_VERSION_SOURCE=${CICD_VERSION_SOURCE}" \
      "VERSION_COMMIT=${CTX_COMMIT}" "VERSION_BUILD=${CTX_BUILD_NUMBER}" 2>/dev/null || true
  fi
}

# is_final_version VERSION : true for versions without pre-release suffix.
is_final_version() { ! ver_is_prerelease "$1"; }
