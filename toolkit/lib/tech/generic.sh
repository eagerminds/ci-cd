# shellcheck shell=bash
# Generic adapter: plain static sites or any project without a supported
# descriptor. Version from a VERSION file, otherwise from git tags.
# Build/test have no default behavior: use `--command` when needed.
#   CICD_PACKAGE_SOURCE   directory to package (default: public/ if present, else .)

tech_generic_detect() { return 0; }
tech_generic_dev_suffix() { echo ""; }

tech_generic_version_source() {
  if [[ -f VERSION ]]; then echo descriptor; else echo tag; fi
}

tech_generic_version_get() { tr -d '[:space:]' < VERSION; }

tech_generic_version_set() {
  [[ -f VERSION ]] || return 0
  printf '%s\n' "$1" > VERSION
}

tech_generic_build() { log_warn "Generic project: no build defined (use --command)."; }
tech_generic_test()  { log_warn "Generic project: no tests defined (use --command)."; }

tech_generic_package() {
  local src="${CICD_PACKAGE_SOURCE:-}" kind="${PACKAGE_KIND:-auto}"
  if [[ -z "$src" ]]; then
    if [[ -d public ]]; then src=public; else src=.; fi
  fi
  validate_dir CICD_PACKAGE_SOURCE "$src"
  if [[ "$kind" == static || ( "$kind" == auto && -f "$src/index.html" ) ]]; then
    rm -rf "$CICD_ARTIFACTS_DIR/static"
    mkdir -p "$CICD_ARTIFACTS_DIR/static"
    (cd "$src" && tar --exclude=.git --exclude=.cicd -cf - .) | (cd "$CICD_ARTIFACTS_DIR/static" && tar -xf -)
    artifacts_add static "$CICD_ARTIFACTS_DIR/static"
  else
    local out="$CICD_ARTIFACTS_DIR/${CTX_REPO_SLUG}-${CICD_ARTIFACT_VERSION}.zip"
    zip_dir "$src" "$out"
    artifacts_add zip "$out"
  fi
}

tech_generic_sonar() { sonar_cli_scan; }

tech_generic_publish_codeartifact() {
  local repo="$1" f
  f="$(find "$CICD_ARTIFACTS_DIR" -maxdepth 1 -name '*.zip' 2>/dev/null | head -n1)"
  [[ -n "$f" ]] || die_pre "No zip artifact found in ${CICD_ARTIFACTS_DIR}. Run 'cicd package' first."
  ca_token
  ca_publish_generic "$f" "$CTX_REPO_SLUG" "$CICD_ARTIFACT_VERSION" "$repo"
  report_set published_version "$CICD_ARTIFACT_VERSION"
}
