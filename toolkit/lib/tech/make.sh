# shellcheck shell=bash
# Make adapter: projects whose build is driven by a Makefile (C/C++, Go, Rust,
# documentation, infrastructure, mixed repositories...) and that have no other
# supported descriptor (force it with --tech make otherwise). The Makefile owns
# the logic; the toolkit runs its targets and handles versions, artifacts,
# reports and publication.
#   CICD_MAKE_BUILD_TARGET     target of build    (default: build)
#   CICD_MAKE_TEST_TARGET      target of test     (default: test)
#   CICD_MAKE_PACKAGE_TARGET   target of package  (default: package)
#   CICD_MAKE_ARTIFACTS        files produced by the package target, as globs
#                              separated by spaces (default: dist/*)
# --args are passed to make (e.g. "-j4 GOFLAGS=-trimpath"). The targets get the
# toolkit context in the environment: CICD_ARTIFACT_VERSION (package),
# CICD_ENVIRONMENT, GITHUB_*...
# Version: VERSION file, otherwise git tags (as the generic adapter).

tech_make_detect() { [[ -f Makefile || -f makefile || -f GNUmakefile ]]; }
tech_make_dev_suffix() { echo ""; }
tech_make_version_source() { tech_generic_version_source; }
tech_make_version_get() { tech_generic_version_get; }
tech_make_version_set() { tech_generic_version_set "$@"; }

# _make_has_target TARGET : the Makefile defines TARGET (make -q exits 2 when
# there is no rule for it).
_make_has_target() {
  local rc=0
  make -q "$1" >/dev/null 2>&1 || rc=$?
  ((rc != 2))
}

# _make_run ACTION DEFAULT_TARGET [ARGS...] : run the target, or warn when the
# Makefile does not define it.
_make_run() {
  local action="$1" target="$2"
  shift 2
  require_cmd make
  if _make_has_target "$target"; then
    run make "$target" "$@"
  else
    log_warn "The Makefile has no '${target}' target: nothing to ${action} (set CICD_MAKE_${action^^}_TARGET)."
    return 1
  fi
}

tech_make_build() { _make_run build "${CICD_MAKE_BUILD_TARGET:-build}" "$@" || true; }
tech_make_test() { _make_run test "${CICD_MAKE_TEST_TARGET:-test}" "$@" || true; }

tech_make_package() {
  local target="${CICD_MAKE_PACKAGE_TARGET:-package}"
  require_cmd make
  if ! _make_has_target "$target"; then
    log_info "The Makefile has no '${target}' target: packaging as a generic project"
    tech_generic_package
    return
  fi
  run make "$target" "$@"
  local -a files=()
  local pattern f
  for pattern in ${CICD_MAKE_ARTIFACTS:-dist/*}; do
    for f in $pattern; do
      [[ -f "$f" ]] && files+=("$f")
    done
  done
  ((${#files[@]})) || die "'make ${target}' produced no files matching '${CICD_MAKE_ARTIFACTS:-dist/*}' (set CICD_MAKE_ARTIFACTS)."
  artifacts_add file "${files[@]}"
}

tech_make_sonar() { sonar_cli_scan; }

# Generic package in CodeArtifact: the only artifact, or a zip of all of them.
tech_make_publish_codeartifact() {
  local repo="$1" f
  local -a files=()
  while IFS= read -r f; do files+=("$f"); done < <(
    find "$CICD_ARTIFACTS_DIR" -maxdepth 1 -type f ! -name MANIFEST 2>/dev/null | sort)
  ((${#files[@]})) || die_pre "No artifacts in ${CICD_ARTIFACTS_DIR}. Run 'cicd package' first."
  if ((${#files[@]} > 1)); then
    f="$(tmp_dir)/${CTX_REPO_SLUG}-${CICD_ARTIFACT_VERSION}.zip"
    (cd "$CICD_ARTIFACTS_DIR" && run zip -q -j "$f" "${files[@]##*/}")
  else
    f="${files[0]}"
  fi
  ca_token
  ca_publish_generic "$f" "$CTX_REPO_SLUG" "$CICD_ARTIFACT_VERSION" "$repo"
  report_set published_version "$CICD_ARTIFACT_VERSION"
}
