# shellcheck shell=bash
# .NET adapter (*.sln, *.slnx, *.csproj).
# Version: <Version> (or <VersionPrefix>/<VersionSuffix>) in
# Directory.Build.props or in the project file.
#   CICD_DOTNET_PROJECT        solution/project to build (default: the .sln at the root)
#   CICD_DOTNET_CONFIGURATION  build configuration       (default: Release)
#   CICD_DOTNET_VERSION_FILE   file holding <Version>     (default: auto)

tech_dotnet_detect() {
  [[ -n "$(find . -maxdepth 3 \( -name '*.sln' -o -name '*.slnx' -o -name '*.csproj' -o -name '*.fsproj' \) \
    ! -path '*/bin/*' ! -path '*/obj/*' ! -path './node_modules/*' ! -path './vendor/*' 2>/dev/null | head -n1)" ]]
}
tech_dotnet_version_source() { echo descriptor; }
tech_dotnet_dev_suffix() { echo ""; }

_dotnet_target() {
  local -a t=()
  if [[ -n "${CICD_DOTNET_PROJECT:-}" ]]; then
    validate_file CICD_DOTNET_PROJECT "$CICD_DOTNET_PROJECT"
    printf '%s' "$CICD_DOTNET_PROJECT"
    return
  fi
  mapfile -t t < <(find . -maxdepth 1 \( -name '*.sln' -o -name '*.slnx' \) | sort)
  ((${#t[@]} == 1)) && printf '%s' "${t[0]}"
  return 0
}

_dotnet() { require_cmd dotnet; DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1 run dotnet "$@"; }

_dotnet_cfg() { printf '%s' "${CICD_DOTNET_CONFIGURATION:-Release}"; }

_dotnet_version_file() {
  local f
  if [[ -n "${CICD_DOTNET_VERSION_FILE:-}" ]]; then printf '%s' "$CICD_DOTNET_VERSION_FILE"; return; fi
  for f in Directory.Build.props $(find . -maxdepth 3 \( -name '*.csproj' -o -name '*.fsproj' \) ! -path '*/bin/*' ! -path '*/obj/*' | sort); do
    if [[ -f "$f" ]] && grep -qE '<(Version|VersionPrefix)>' "$f"; then printf '%s' "$f"; return; fi
  done
}

_xml_value() { sed -nE "s#.*<$1>[[:space:]]*([^<[:space:]]+)[[:space:]]*</$1>.*#\1#p" "$2" | head -n1; }

tech_dotnet_version_get() {
  local f v prefix suffix
  f="$(_dotnet_version_file)"
  [[ -n "$f" ]] || die_pre "No <Version> found. Declare it in Directory.Build.props (or set CICD_DOTNET_VERSION_FILE)."
  v="$(_xml_value Version "$f")"
  if [[ -z "$v" ]]; then
    prefix="$(_xml_value VersionPrefix "$f")"
    suffix="$(_xml_value VersionSuffix "$f")"
    v="${prefix}${suffix:+-$suffix}"
  fi
  printf '%s' "$v"
}

tech_dotnet_version_set() {
  local f new="$1" core suffix
  f="$(_dotnet_version_file)"
  if grep -qE '<Version>' "$f"; then
    sed_inplace "s#<Version>[^<]*</Version>#<Version>${new}</Version>#" "$f"
  else
    core="$(ver_core "$new")"
    suffix="$(ver_suffix "$new")"
    sed_inplace "s#<VersionPrefix>[^<]*</VersionPrefix>#<VersionPrefix>${core}</VersionPrefix>#" "$f"
    if grep -qE '<VersionSuffix>' "$f"; then
      sed_inplace "s#<VersionSuffix>[^<]*</VersionSuffix>#<VersionSuffix>${suffix}</VersionSuffix>#" "$f"
    fi
  fi
}

tech_dotnet_ca_resolution() { ca_login_tool dotnet "$CICD_CODEARTIFACT_REPOSITORY"; }

tech_dotnet_build() {
  local target
  target="$(_dotnet_target)"
  _dotnet restore ${target:+"$target"}
  _dotnet build ${target:+"$target"} -c "$(_dotnet_cfg)" --no-restore "$@"
}

_dotnet_run_tests() {
  local target
  target="$(_dotnet_target)"
  mkdir -p test-results/dotnet
  _dotnet test ${target:+"$target"} -c "$(_dotnet_cfg)" \
    --logger trx --results-directory test-results/dotnet \
    --collect "XPlat Code Coverage" "$@" \
    -- DataCollectionRunSettings.DataCollectors.DataCollector.Configuration.Format=opencover,cobertura
}

tech_dotnet_test() {
  local rc=0
  _dotnet_run_tests "$@" || rc=$?
  # Test reporters understand JUnit XML: convert TRX reports when possible.
  if has_cmd trx2junit && compgen -G "test-results/dotnet/*.trx" >/dev/null; then
    trx2junit test-results/dotnet/*.trx >/dev/null 2>&1 || log_warn "TRX to JUnit conversion failed"
  fi
  return "$rc"
}

tech_dotnet_package() {
  local target kind="${PACKAGE_KIND:-app}" v="$CICD_ARTIFACT_VERSION"
  target="$(_dotnet_target)"
  if [[ "$kind" == library ]]; then
    _dotnet pack ${target:+"$target"} -c "$(_dotnet_cfg)" -o "$CICD_ARTIFACTS_DIR/nuget" \
      "-p:Version=${v}" "-p:PackageVersion=${v}" "$@"
    artifacts_add nuget "$CICD_ARTIFACTS_DIR"/nuget/*.nupkg
  else
    [[ "$target" == *.sln* ]] && log_warn "Publishing a solution: set CICD_DOTNET_PROJECT to the application project."
    local out="$CICD_ARTIFACTS_DIR/publish"
    rm -rf "$out"
    _dotnet publish ${target:+"$target"} -c "$(_dotnet_cfg)" -o "$out" "-p:Version=${v}" "$@"
    zip_dir "$out" "$CICD_ARTIFACTS_DIR/${CTX_REPO_SLUG}-${v}.zip"
    artifacts_add zip "$CICD_ARTIFACTS_DIR/${CTX_REPO_SLUG}-${v}.zip"
  fi
}

tech_dotnet_sonar() {
  require_cmd dotnet-sonarscanner "Use the cicd dotnet runner image."
  local -a begin=() p
  local line key val
  while IFS= read -r line; do
    key="${line%%=*}" val="${line#*=}"
    case "$key" in
      sonar.projectKey) begin+=("/k:${val}") ;;
      sonar.projectName) begin+=("/n:${val}") ;;
      sonar.projectVersion) begin+=("/v:${val}") ;;
      sonar.organization) begin+=("/o:${val}") ;;
      *) begin+=("/d:${key}=${val}") ;;
    esac
  done < <(sonar_props)
  begin+=("/d:sonar.host.url=${SONAR_HOST_URL}" "/d:sonar.token=${SONAR_TOKEN}"
    "/d:sonar.cs.opencover.reportsPaths=test-results/dotnet/**/coverage.opencover.xml"
    "/d:sonar.cs.vstest.reportsPaths=test-results/dotnet/*.trx")
  _dotnet sonarscanner begin "${begin[@]}"
  tech_dotnet_build "$@"
  _dotnet_run_tests || log_warn "Tests failed during analysis; the quality gate will reflect it."
  _dotnet sonarscanner end "/d:sonar.token=${SONAR_TOKEN}"
}

tech_dotnet_publish_codeartifact() {
  local repo="$1"
  compgen -G "$CICD_ARTIFACTS_DIR/nuget/*.nupkg" >/dev/null \
    || die_pre "No .nupkg found in ${CICD_ARTIFACTS_DIR}/nuget. Run 'cicd package --kind library' first."
  ca_login_tool dotnet "$repo"
  local pkg
  for pkg in "$CICD_ARTIFACTS_DIR"/nuget/*.nupkg; do
    run_mut dotnet nuget push "$pkg" --source "${CICD_CODEARTIFACT_DOMAIN}/${repo}" "${PUBLISH_EXTRA_ARGS[@]}"
  done
  report_set published_version "$CICD_ARTIFACT_VERSION"
}

tech_dotnet_publish_github() {
  compgen -G "$CICD_ARTIFACTS_DIR/nuget/*.nupkg" >/dev/null \
    || die_pre "No .nupkg found in ${CICD_ARTIFACTS_DIR}/nuget. Run 'cicd package --kind library' first."
  local pkg source="https://nuget.pkg.github.com/${GITHUB_PACKAGES_OWNER}/index.json"
  mask "$GITHUB_PACKAGES_TOKEN"
  for pkg in "$CICD_ARTIFACTS_DIR"/nuget/*.nupkg; do
    run_mut dotnet nuget push "$pkg" --source "$source" --api-key "$GITHUB_PACKAGES_TOKEN" "${PUBLISH_EXTRA_ARGS[@]}"
  done
  report_set published_version "$CICD_ARTIFACT_VERSION"
}

# tech_dotnet_install : the NuGet package in INSTALL_REPOSITORY/nuget, a local
# NuGet source.
tech_dotnet_install() {
  local dest="$INSTALL_REPOSITORY/nuget" file
  PACKAGE_KIND=library tech_dotnet_package "${INSTALL_EXTRA_ARGS[@]}"
  mkdir -p "$dest"
  for file in "$CICD_ARTIFACTS_DIR"/nuget/*.nupkg; do cp "$file" "$dest/"; done
  _install_done "$dest" "dotnet nuget add source ${dest} --name local" \
    "dotnet add package <name> --version ${CICD_ARTIFACT_VERSION}"
}
