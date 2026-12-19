#!/usr/bin/env bash
# Resolves the runner image of the cicd action (step "Resolve the runner image").
#
#   INPUT_IMAGE        base, java:25, node:26-browsers..., a full image reference,
#                      native, or auto (the toolchain of the project, see below)
#   INPUT_TOOLKIT_REF  version of the toolkit, when the action is not used by a
#                      version tag (the reusable workflows pass their own
#                      reference, job.workflow_ref); else
#   ACTION_REF         the reference the action is used with (v1, v1.5.0-dev.12...)
#   PROJECT_DIR        project directory inside GITHUB_WORKSPACE (auto)
#
# Writes image=<reference> and toolchain=<tech:toolchain> to GITHUB_OUTPUT. The version of the toolkit selects
# the tag: v1 -> <toolchain>-1; v1.5.0-dev.12 -> <toolchain>-1.5.0-dev.12; any
# other reference (a branch, a commit) -> the moving <toolchain>-dev.
#
# auto reads the .tool-versions of the project (asdf/mise format, "tool version"):
#   java (temurin-25.0.1+8, 21, corretto-17...) -> java:<major>
#   nodejs -> node:<major>   php, python, swift, dotnet -> <tech>:<major.minor>
# With several tools, the descriptors of the project choose (pom.xml or Gradle ->
# java, *.csproj/*.sln -> dotnet, Package.swift -> swift, package.json -> node,
# composer.json -> php, pyproject.toml/setup.py/requirements.txt -> python).
# Without .tool-versions: base (generic and make projects).
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
matrix="${CICD_IMAGES_MATRIX:-$here/../../images/matrix.txt}"
input="${INPUT_IMAGE:-base}"

fail() { echo "::error::$*"; exit 2; }

# toolkit_tag : the version of the toolkit in the image tags.
toolkit_tag() {
  local ref="${INPUT_TOOLKIT_REF:-${ACTION_REF:-}}"
  # A workflow reference (owner/repo/.github/workflows/x.yml@refs/tags/v1) or a ref.
  ref="${ref##*@}"
  ref="${ref#refs/tags/}"
  if [[ "$ref" =~ ^v([0-9]+(\.[0-9]+){0,2}|[0-9]+\.[0-9]+\.[0-9]+-dev\.[0-9]+)$ ]]; then
    echo "${BASH_REMATCH[1]}"
  else
    echo dev
  fi
}

# toolchains TECH : the toolchains of TECH in the image matrix.
toolchains() {
  awk -v tech="$1" '!/^#/ && $1 == tech && $2 != "-" { print $2 }' "$matrix" | sort -V | paste -sd ' ' -
}

# tool_version DIR TOOL... : the version of the first TOOL in DIR/.tool-versions.
tool_version() {
  local dir="$1" tool v
  shift
  for tool in "$@"; do
    v="$(awk -v t="$tool" '!/^[[:space:]]*#/ && $1 == t { print $2; exit }' "$dir/.tool-versions")"
    [[ -n "$v" ]] && { echo "$v"; return 0; }
  done
  return 0
}

# toolchain_of TECH VERSION : the toolchain of an image for a tool version.
toolchain_of() {
  local tech="$1" v="$2"
  case "$tech" in
    java|node) [[ "$v" =~ ([0-9]+) ]] && echo "${BASH_REMATCH[1]}" ;;
    *) [[ "$v" =~ ([0-9]+)\.([0-9]+) ]] && echo "${BASH_REMATCH[1]}.${BASH_REMATCH[2]}" ;;
  esac
}

# has DIR PATTERN... : DIR has a file matching any PATTERN.
has() {
  local dir="$1" pattern
  shift
  for pattern in "$@"; do
    compgen -G "$dir/$pattern" >/dev/null && return 0
  done
  return 1
}

# auto_image DIR : sets AUTO_IMAGE to tech:toolchain of the project in DIR, or
# base (a global, not an output: fail must reach the log).
auto_image() {
  local dir="$1" tech tools v toolchain available described=true
  local -a order=()
  if has "$dir" pom.xml 'build.gradle*' 'settings.gradle*'; then order+=(java); fi
  if has "$dir" '*.csproj' '*.sln'; then order+=(dotnet); fi
  if has "$dir" Package.swift; then order+=(swift); fi
  if has "$dir" package.json; then order+=(node); fi
  if has "$dir" composer.json; then order+=(php); fi
  if has "$dir" pyproject.toml setup.py requirements.txt; then order+=(python); fi
  if [[ ! -f "$dir/.tool-versions" ]]; then
    ((${#order[@]} == 0)) || fail "image auto: add a .tool-versions to ${dir#"${GITHUB_WORKSPACE:-}/"} with the version of ${order[0]} (e.g. \"$(_example "${order[0]}")\"), or set the image"
    AUTO_IMAGE=base
    return
  fi
  # Without a known descriptor, any tool of the file.
  if ((${#order[@]} == 0)); then
    described=false
    order=(java dotnet swift node php python)
  fi
  for tech in "${order[@]}"; do
    case "$tech" in
      java) tools="java" ;;
      node) tools="nodejs node" ;;
      dotnet) tools="dotnet dotnet-core" ;;
      *) tools="$tech" ;;
    esac
    # shellcheck disable=SC2086
    v="$(tool_version "$dir" $tools)"
    [[ -n "$v" ]] || continue
    toolchain="$(toolchain_of "$tech" "$v")"
    available="$(toolchains "$tech")"
    [[ -n "$toolchain" && " $available " == *" $toolchain "* ]] \
      || fail "No ${tech} image for '${v}' (.tool-versions of ${dir#"${GITHUB_WORKSPACE:-}/"}): available ${tech} toolchains: ${available}"
    AUTO_IMAGE="${tech}:${toolchain}"
    return
  done
  [[ "$described" == false ]] || fail "image auto: the .tool-versions of ${dir#"${GITHUB_WORKSPACE:-}/"} has no version of ${order[0]} (e.g. \"$(_example "${order[0]}")\")"
  AUTO_IMAGE=base
}

# _example TECH : a line of .tool-versions for TECH.
_example() {
  case "$1" in
    java) echo "java temurin-25" ;;
    node) echo "nodejs 26" ;;
    dotnet) echo "dotnet 10.0" ;;
    swift) echo "swift 6.4" ;;
    php) echo "php 8.5" ;;
    python) echo "python 3.13" ;;
  esac
}

if [[ "$input" == native ]]; then
  [[ "${RUNNER_OS:-Linux}" != Windows ]] || fail "image native needs a Linux or macOS runner"
  image=native
elif [[ "$input" == */* ]]; then
  [[ "$input" =~ ^[a-z0-9.-]+(:[0-9]+)?/[a-z0-9._/-]+(:[A-Za-z0-9._-]+|@sha256:[a-f0-9]{64})?$ ]] \
    || fail "Invalid image reference '${input}'"
  image="$input"
else
  if [[ "$input" == auto ]]; then
    dir="${GITHUB_WORKSPACE:-$PWD}/${PROJECT_DIR:-.}"
    [[ -d "$dir" ]] || fail "image auto: project directory '${PROJECT_DIR:-.}' not found"
    auto_image "$dir"
    input="$AUTO_IMAGE"
    echo "image auto: ${input} (project ${PROJECT_DIR:-.})"
  fi
  [[ "$input" =~ ^[a-z]+(:[A-Za-z0-9._-]+)?$ ]] || fail "Invalid image '${input}' (expected e.g. base, java:25, node:26, auto)"
  tech="${input%%:*}" toolchain=""
  [[ "$input" == *:* ]] && toolchain="${input#*:}-"
  image="ghcr.io/eagerminds/cicd-${tech}:${toolchain}$(toolkit_tag)"
fi
# The toolchain without the version of the toolkit: the key of the dependency cache.
{ echo "image=${image}"; echo "toolchain=${input}"; } >> "$GITHUB_OUTPUT"
echo "Runner image: ${image}"
