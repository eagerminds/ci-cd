# shellcheck shell=bash
# cicd install - install the library in the local repository of its ecosystem.

usage() {
  cat <<'EOF2'
Usage: cicd install [options]

Installs the library of the project in the local repository of its ecosystem,
so that the projects of this machine (and their IDE) use it before it is
published. The version is the one of the descriptor (CICD_VERSION to change it);
tests are not run.

  maven    mvn install in the local Maven repository
  gradle   gradle publishToMavenLocal (maven-publish plugin)
  node     npm pack in <repository>/npm (at the root of a workspace, every
           package that is not private)          -> npm install <tarball>
  php      dist zip with its version in <repository>/composer
                                                 -> a Composer "artifact" repository
  python   wheel and sdist in <repository>/python -> pip install --find-links
  dotnet   NuGet package in <repository>/nuget   -> a local NuGet source
  swift    the package in <repository>/swift/<name>/<version>/<name> -> .package(path:)
  make, generic  the artifacts of 'cicd package' in <repository>/generic/<name>/<version>

In a container running as root, the files written take the owner of the
repository (or of the project when the repository is owned by root).

Options:
  --repository DIR        Local repository (default: ~/.cicd/repository)     [CICD_LOCAL_REPOSITORY]
  --maven-repository DIR  Local Maven repository (default: the one of Maven,
                          ~/.m2/repository)                                  [CICD_MAVEN_REPOSITORY]
  --args "ARGS"           Extra arguments for the build tool                 [CICD_INSTALL_ARGS]
  --tech, --project-dir, --dry-run, --debug
EOF2
}

op_main() {
  cli_init "repository= maven-repository= args=" "$@"
  op_begin
  tech_detect
  version_resolve
  # The version of the descriptor, as the build tools install it.
  if [[ -z "${CICD_VERSION:-}" && "$CICD_VERSION_SOURCE" == descriptor ]]; then
    CICD_ARTIFACT_VERSION="$CICD_PROJECT_VERSION"
    export CICD_ARTIFACT_VERSION
  fi
  INSTALL_REPOSITORY="$(_install_dir "$(opt repository CICD_LOCAL_REPOSITORY "${HOME}/.cicd/repository")")"
  INSTALL_MAVEN_REPOSITORY="$(opt maven-repository CICD_MAVEN_REPOSITORY)"
  [[ -z "$INSTALL_MAVEN_REPOSITORY" ]] || INSTALL_MAVEN_REPOSITORY="$(_install_dir "$INSTALL_MAVEN_REPOSITORY")"
  mapfile -t INSTALL_EXTRA_ARGS < <(split_args "$(opt args CICD_INSTALL_ARGS)")
  export INSTALL_REPOSITORY INSTALL_MAVEN_REPOSITORY
  report_set technology "$CICD_TECH_DETECTED"
  report_set version "$CICD_ARTIFACT_VERSION"
  log_info "Technology: ${CICD_TECH_DETECTED} | version ${CICD_ARTIFACT_VERSION}"

  # The files written after the marker are the ones that may need an owner.
  if is_dry_run; then
    log_warn "Dry-run: ${CICD_ARTIFACT_VERSION} would be installed in ${INSTALL_REPOSITORY}${INSTALL_MAVEN_REPOSITORY:+ and ${INSTALL_MAVEN_REPOSITORY}}."
    return 0
  fi
  local marker
  marker="$(tmp_file)"
  touch -d "@$(($(date +%s) - 1))" "$marker" 2>/dev/null || true
  if tech_supports install; then
    tech_call install
  else
    _install_artifacts
  fi
  _install_own "$marker"
}

# _install_dir DIR : DIR as an absolute path (~ expanded), created if missing.
_install_dir() {
  local dir="$1"
  [[ "$dir" != "~"* ]] || dir="${HOME}${dir#\~}"
  [[ "$dir" == /* ]] || dir="${CTX_ROOT:-$PWD}/${dir}"
  is_dry_run || mkdir -p "$dir" 2>/dev/null || die_pre "Cannot create the local repository ${dir}"
  printf '%s' "$dir"
}

# _install_artifacts : 'cicd package' and its artifacts copied to the local
# repository (make, generic).
_install_artifacts() {
  local name dest type file
  tech_call package "${INSTALL_EXTRA_ARGS[@]}"
  name="$CTX_REPO_SLUG"
  dest="$INSTALL_REPOSITORY/generic/${name}/${CICD_ARTIFACT_VERSION}"
  [[ -f "$CICD_ARTIFACTS_DIR/MANIFEST" ]] || die "'cicd package' left no artifacts."
  rm -rf "$dest"
  mkdir -p "$dest"
  while IFS=$'\t' read -r type file _; do
    [[ "$type" != sbom && -e "$CICD_WORKDIR/$file" ]] || continue
    cp -R "$CICD_WORKDIR/$file" "$dest/"
  done < "$CICD_ARTIFACTS_DIR/MANIFEST"
  _install_done "$dest" "the artifacts of ${name} ${CICD_ARTIFACT_VERSION}"
}

# _install_done LOCATION USAGE... : reports where the library is and how to use it.
_install_done() {
  local location="$1" line
  shift
  report_set location "$location"
  log_success "Installed in ${location}"
  for line in "$@"; do log_info "  ${line}"; done
}

# _install_own MARKER : running as root (a container), the files of the local
# repositories written after MARKER take the owner of the repository, or of the
# project when the repository belongs to root (a mount point created by Docker).
_install_own() {
  [[ "$(id -u)" == 0 ]] || return 0
  local repo owner
  for repo in "$INSTALL_REPOSITORY" "${INSTALL_MAVEN_REPOSITORY:-${HOME}/.m2/repository}"; do
    [[ -d "$repo" ]] || continue
    owner="$(stat -c '%u:%g' "$repo" 2>/dev/null)" || continue
    [[ "$owner" != 0:* ]] || owner="$(stat -c '%u:%g' "$CICD_WORKDIR" 2>/dev/null)" || continue
    [[ "$owner" != 0:* ]] || continue
    log_debug "Owner of the files written in ${repo}: ${owner}"
    chown "$owner" "$repo" 2>/dev/null || true
    find "$repo" -newer "$1" -uid 0 -exec chown -h "$owner" {} + 2>/dev/null || true
  done
}
