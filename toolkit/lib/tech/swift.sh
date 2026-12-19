# shellcheck shell=bash
# Swift adapter: macOS desktop apps (Xcode projects and workspaces) and Swift
# packages (SwiftPM). Xcode only exists on macOS: run the action with
# `image: native` on a macOS runner (the toolkit then runs on the runner, not in
# a container). Swift packages build wherever a Swift toolchain is installed:
# the swift runner images (Linux) or a Mac.
#
# Mode (CICD_SWIFT_MODE, auto-detected): xcode when there is a *.xcworkspace or
# *.xcodeproj in the project directory, spm when there is only Package.swift.
#
# Xcode:
#   CICD_XCODE_VERSION        Xcode to use (e.g. 16.4 -> /Applications/Xcode_16.4.app)
#   CICD_XCODE_WORKSPACE      workspace       (default: the only *.xcworkspace)
#   CICD_XCODE_PROJECT        project         (default: the only *.xcodeproj)
#   CICD_XCODE_SCHEME         scheme          (default: the only shared scheme, or
#                             the one named as the workspace/project)
#   CICD_XCODE_CONFIGURATION  configuration of build/package (default: Release)
#   CICD_XCODE_DESTINATION    destination of build/package (default: generic/platform=macOS)
#   CICD_XCODE_TEST_DESTINATION  destination of test (default: platform=macOS)
#   CICD_XCODE_TEST_PLAN      test plan of test (default: the scheme's)
#   CICD_XCODE_SIGNING        adhoc: "Sign to Run Locally", no certificates (default,
#                               except package with CICD_APPLE_CERTIFICATE_P12);
#                             developer-id: the "Developer ID Application" certificate
#                               of the team with hardened runtime (default of package
#                               with CICD_APPLE_CERTIFICATE_P12);
#                             project: the project's own settings (manual profiles, or
#                               automatic signing with the App Store Connect API key);
#                             none: CODE_SIGNING_ALLOWED=NO
#   CICD_XCODE_EXPORT_METHOD  export of package: developer-id (default when it signs
#                             with developer-id or project) or none (the app of the archive)
#   CICD_XCODE_EXPORT_OPTIONS own ExportOptions.plist (default: generated)
#   CICD_XCODE_PACKAGE_FORMATS  zip and/or dmg, space-separated (default: zip)
#   CICD_XCODE_DMG_VOLUME_NAME  volume name of the disk image (default: the app name)
#   CICD_APPLE_NOTARIZE       auto (default: when there are credentials), true, false
#   CICD_XCODE_BUILD_NUMBER   CFBundleVersion of package (default: the run number)
# Certificates, profiles and notary credentials: see lib/apple.sh.
# SwiftPM:
#   CICD_SWIFT_ARCHS          architectures of package (e.g. "arm64 x86_64" for a
#                             universal binary on macOS; default: the host's)
#   CICD_SWIFT_REGISTRY_SCOPE scope of the library in a Swift registry (default:
#                             the owner of the repository, lower case)
#   CICD_SWIFT_REGISTRY_NAME  name of the library in the registry (default: the
#                             name in Package.swift)
# Both:
#   CICD_SWIFT_COVERAGE       code coverage in test (default: true)
#   CICD_SWIFTPM_CACHE        shared cache of package dependencies (set by the action)
#
# Version: MARKETING_VERSION (CFBundleShortVersionString) of the xcconfig files
# or of project.pbxproj; Swift packages: a VERSION file next to Package.swift
# when there is one (e.g. generated packages). The rest use git tags.
# `package` stamps MARKETING_VERSION=<N.N.N> and CURRENT_PROJECT_VERSION=<build>
# in the archive (Info.plist must use $(MARKETING_VERSION) and
# $(CURRENT_PROJECT_VERSION), the Xcode default) without changing the files.

readonly _XCODE_BUILD_DIR=".build/xcode"

tech_swift_detect() {
  [[ -f Package.swift ]] || compgen -G '*.xcworkspace' >/dev/null || compgen -G '*.xcodeproj' >/dev/null
}
tech_swift_dev_suffix() { echo ""; }

_swift_mode() {
  local mode="${CICD_SWIFT_MODE:-}"
  if [[ -n "$mode" ]]; then
    validate_enum CICD_SWIFT_MODE "$mode" "xcode|spm"
  elif [[ -n "${CICD_XCODE_WORKSPACE:-}${CICD_XCODE_PROJECT:-}" ]] \
      || compgen -G '*.xcworkspace' >/dev/null || compgen -G '*.xcodeproj' >/dev/null; then
    mode=xcode
  else
    mode=spm
  fi
  printf '%s' "$mode"
}

_swift_coverage() { is_true "${CICD_SWIFT_COVERAGE:-true}"; }

# _swift_zip SOURCE OUTPUT_ZIP : zip of SOURCE (its name included). ditto keeps
# what an app bundle needs (symlinks, extended attributes, signatures).
_swift_zip() {
  local src="$1" out="$2"
  mkdir -p "$(dirname "$out")"
  rm -f "$out"
  if has_cmd ditto; then
    run ditto -c -k --sequesterRsrc --keepParent "$src" "$out"
  else
    local abs
    abs="$(cd "$(dirname "$out")" && pwd)/$(basename "$out")"
    (cd "$(dirname "$src")" && run zip -qry "$abs" "$(basename "$src")")
  fi
}

# --- versions ----------------------------------------------------------------
# _swift_version_files : xcconfig files, then project.pbxproj files, that set
# MARKETING_VERSION to a literal value.
_swift_version_files() {
  local f
  local -a files=()
  mapfile -t files < <(
    find . -maxdepth 4 -name '*.xcconfig' ! -path './.build/*' ! -path './.cicd/*' ! -path '*/Pods/*' \
      ! -path '*/SourcePackages/*' 2>/dev/null | sort
    find . -maxdepth 4 -name project.pbxproj ! -path './.build/*' ! -path './.cicd/*' ! -path '*/Pods/*' \
      2>/dev/null | sort)
  for f in "${files[@]}"; do
    grep -Eq '^[[:space:]]*MARKETING_VERSION[[:space:]]*=[[:space:]]*"?[0-9]' "$f" && printf '%s\n' "${f#./}"
  done
  return 0
}

# _swift_versions : distinct literal values of MARKETING_VERSION, as N.N.N.
_swift_versions() {
  local f
  _swift_version_files | while IFS= read -r f; do
    sed -nE 's/^[[:space:]]*MARKETING_VERSION[[:space:]]*=[[:space:]]*"?([0-9][0-9.]*)"?.*$/\1/p' "$f"
  done | awk -F. '{ printf "%d.%d.%d\n", $1, $2, $3 }' | sort -u
}

tech_swift_version_source() {
  if [[ "$(_swift_mode)" == xcode ]]; then
    if [[ -n "$(_swift_version_files)" ]]; then echo descriptor; else echo tag; fi
  elif [[ -f VERSION ]]; then
    echo descriptor
  else
    echo tag
  fi
}

# Xcode: the highest value (test targets created by Xcode keep
# MARKETING_VERSION = 1.0). SwiftPM: the VERSION file.
tech_swift_version_get() {
  if [[ "$(_swift_mode)" == spm ]]; then
    if [[ -f VERSION ]]; then tr -d '[:space:]' < VERSION; fi
    return 0
  fi
  local -a versions=()
  local v best=""
  mapfile -t versions < <(_swift_versions)
  for v in "${versions[@]}"; do
    if [[ -z "$best" || "$(ver_compare "$v" "$best")" == 1 ]]; then best="$v"; fi
  done
  if ((${#versions[@]} > 1)); then
    log_warn "MARKETING_VERSION differs between targets (${versions[*]}): using ${best} (the next 'cicd release' writes its version in every target)."
  fi
  printf '%s' "$best"
}

# Every literal MARKETING_VERSION (all targets, xcconfig and project files), or
# the VERSION file of a Swift package.
tech_swift_version_set() {
  local version="$1" f tmp
  if [[ "$(_swift_mode)" == spm ]]; then
    if [[ -f VERSION ]]; then printf '%s\n' "$version" > VERSION; fi
    return 0
  fi
  [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
    || die_usage "MARKETING_VERSION must be N.N.N (Apple does not accept '${version}')"
  while IFS= read -r f; do
    tmp="$(tmp_file)"
    sed -E "s/^([[:space:]]*MARKETING_VERSION[[:space:]]*=[[:space:]]*)\"?[0-9][0-9.]*\"?/\1${version}/" "$f" > "$tmp"
    cat "$tmp" > "$f"
    log_info "MARKETING_VERSION = ${version} in ${f}"
  done < <(_swift_version_files)
}

# --- Xcode -------------------------------------------------------------------
_XC=()
_XC_SCHEME=""
_XC_SIGNING=""

# _xcode_init : Xcode version, workspace/project and scheme.
_xcode_init() {
  [[ -n "$_XC_SCHEME" ]] && return 0
  require_cmd xcodebuild "Xcode projects need macOS: run the action with 'image: native' on a macOS runner."
  _xcode_select
  local -a found=()
  if [[ -n "${CICD_XCODE_WORKSPACE:-}" ]]; then
    validate_dir CICD_XCODE_WORKSPACE "$CICD_XCODE_WORKSPACE"
    _XC=(-workspace "$CICD_XCODE_WORKSPACE")
  elif [[ -n "${CICD_XCODE_PROJECT:-}" ]]; then
    validate_dir CICD_XCODE_PROJECT "$CICD_XCODE_PROJECT"
    _XC=(-project "$CICD_XCODE_PROJECT")
  else
    mapfile -t found < <(compgen -G '*.xcworkspace' || true)
    if ((${#found[@]} > 1)); then
      die_pre "Several workspaces (${found[*]}): set CICD_XCODE_WORKSPACE."
    elif ((${#found[@]} == 1)); then
      _XC=(-workspace "${found[0]}")
    else
      mapfile -t found < <(compgen -G '*.xcodeproj' || true)
      ((${#found[@]} == 1)) || die_pre "Expected one *.xcodeproj (found ${#found[@]}): set CICD_XCODE_PROJECT or CICD_XCODE_WORKSPACE."
      _XC=(-project "${found[0]}")
    fi
  fi
  _XC_SCHEME="${CICD_XCODE_SCHEME:-}"
  if [[ -z "$_XC_SCHEME" ]]; then
    local json name
    name="$(basename "${_XC[1]}")"
    name="${name%.*}"
    json="$(xcodebuild -list -json "${_XC[@]}" 2>/dev/null)" \
      || die_pre "'xcodebuild -list ${_XC[*]}' failed: set CICD_XCODE_SCHEME."
    _XC_SCHEME="$(jq -r --arg n "$name" '((.workspace // .project).schemes // []) as $s
      | if ($s | length) == 1 then $s[0] elif ($s | index($n)) then $n else empty end' <<< "$json")"
    [[ -n "$_XC_SCHEME" ]] || die_pre "Cannot choose a scheme among: $(jq -r '[(.workspace // .project).schemes[]?] | join(", ")' <<< "$json"). Set CICD_XCODE_SCHEME (the scheme must be shared)."
  fi
  log_info "Xcode: ${_XC[*]} -scheme ${_XC_SCHEME}"
}

# _xcode_select : DEVELOPER_DIR of CICD_XCODE_VERSION (GitHub macOS runners
# install /Applications/Xcode_<version>.app).
_xcode_select() {
  local v="${CICD_XCODE_VERSION:-}" dir xcode_app=""
  if [[ -n "$v" ]]; then
    for dir in "/Applications/Xcode_${v}.app" "/Applications/Xcode-${v}.app"; do
      if [[ -d "$dir" ]]; then
        xcode_app="$dir"
        break
      fi
    done
    [[ -n "$xcode_app" ]] \
      || die_pre "Xcode ${v} is not installed. Available: $(find /Applications -maxdepth 1 -name 'Xcode*.app' -exec basename {} \; 2>/dev/null | sort | tr '\n' ' ')"
    export DEVELOPER_DIR="$xcode_app/Contents/Developer"
  fi
  log_info "$(xcodebuild -version 2>/dev/null | tr '\n' ' ')"
}

# _xcode_prepare_signing OPERATION : signing mode of the operation and, when it
# signs for real, the keychain, the profiles and the API key. Main shell only.
_xcode_prepare_signing() {
  local mode="${CICD_XCODE_SIGNING:-}"
  if [[ -z "$mode" ]]; then
    if [[ "$1" == package ]] && apple_has_certificate; then mode=developer-id; else mode=adhoc; fi
  fi
  validate_enum CICD_XCODE_SIGNING "$mode" "adhoc|none|project|developer-id"
  _XC_SIGNING="$mode"
  case "$mode" in
    developer-id)
      apple_signing_setup
      [[ -n "$_APPLE_IDENTITY" ]] \
        || die_pre "CICD_XCODE_SIGNING=developer-id: no 'Developer ID Application' identity (set CICD_APPLE_CERTIFICATE_P12)."
      [[ -n "$_APPLE_TEAM" ]] || die_pre "Cannot determine the team of the certificate: set CICD_APPLE_TEAM_ID." ;;
    project)
      apple_signing_setup
      apple_api_key_setup ;;
  esac
  log_info "Code signing: ${mode}"
  report_set signing "$mode"
}

# _xcode_signing : build settings of the signing mode.
_xcode_signing() {
  case "$_XC_SIGNING" in
    adhoc) printf '%s\n' "CODE_SIGN_IDENTITY=-" CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= PROVISIONING_PROFILE_SPECIFIER= ;;
    none) printf '%s\n' CODE_SIGNING_ALLOWED=NO ;;
    developer-id)
      printf '%s\n' CODE_SIGN_STYLE=Manual "CODE_SIGN_IDENTITY=Developer ID Application" "DEVELOPMENT_TEAM=${_APPLE_TEAM}" \
        ENABLE_HARDENED_RUNTIME=YES "OTHER_CODE_SIGN_FLAGS=--timestamp"
      # Without profiles of its own, no target uses one; with them, the project says which.
      ((${#_APPLE_PROFILE_MAP[@]})) || printf '%s\n' PROVISIONING_PROFILE_SPECIFIER= ;;
    project) _xcode_auth_args ;;
  esac
}

# _xcode_auth_args : automatic signing with the API key (project mode only).
_xcode_auth_args() {
  [[ "$_XC_SIGNING" == project ]] && apple_xcode_auth_args
  return 0
}

# _xcode_run [--junit DIR] ARGS... : xcodebuild for the scheme, its output
# through xcbeautify when available (JUnit report of the tests in DIR).
_xcode_run() {
  local junit=""
  if [[ "$1" == --junit ]]; then junit="$2"; shift 2; fi
  local -a cmd=(xcodebuild "${_XC[@]}" -scheme "$_XC_SCHEME" -derivedDataPath "$_XCODE_BUILD_DIR/DerivedData"
    -skipPackagePluginValidation -skipMacroValidation)
  [[ -n "${CICD_SWIFTPM_CACHE:-}" ]] && cmd+=(-clonedSourcePackagesDirPath "$CICD_SWIFTPM_CACHE/xcode")
  local -a signing=()
  mapfile -t signing < <(_xcode_signing)
  cmd+=("$@" "${signing[@]}")
  if is_true "${CICD_XCODE_BEAUTIFY:-true}" && has_cmd xcbeautify; then
    local -a xb=(xcbeautify)
    [[ "${GITHUB_ACTIONS:-}" == true ]] && xb+=(--renderer github-actions)
    [[ -n "$junit" ]] && xb+=(--report junit --report-path "$junit" --junit-report-filename junit.xml)
    log_cmd "${cmd[@]}"
    "${cmd[@]}" 2>&1 | "${xb[@]}"
  else
    [[ -z "$junit" ]] || log_warn "xcbeautify is not installed: no JUnit report (the results are in the .xcresult bundle)."
    run "${cmd[@]}"
  fi
}

# _xcode_build_number : CFBundleVersion, increasing on every run.
_xcode_build_number() {
  local n="${CICD_XCODE_BUILD_NUMBER:-$CTX_BUILD_NUMBER}"
  [[ "$n" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]] || die_usage "Invalid CICD_XCODE_BUILD_NUMBER '${n}' (expected N, N.N or N.N.N)"
  printf '%s' "$n"
}

_xcode_build() {
  _xcode_init
  _xcode_prepare_signing build
  _xcode_run build -configuration "${CICD_XCODE_CONFIGURATION:-Release}" \
    -destination "${CICD_XCODE_DESTINATION:-generic/platform=macOS}" "$@"
}

_xcode_test() {
  _xcode_init
  _xcode_prepare_signing test
  local bundle="test-results/${_XC_SCHEME}.xcresult"
  rm -rf "$bundle"
  mkdir -p test-results
  local -a args=(test -destination "${CICD_XCODE_TEST_DESTINATION:-platform=macOS}" -resultBundlePath "$bundle")
  [[ -n "${CICD_XCODE_TEST_PLAN:-}" ]] && args+=(-testPlan "$CICD_XCODE_TEST_PLAN")
  _swift_coverage && args+=(-enableCodeCoverage YES)
  _xcode_run --junit test-results "${args[@]}" "$@"
  if _swift_coverage && has_cmd xcrun && [[ -d "$bundle" ]]; then
    if xcrun xccov view --report --json "$bundle" > test-results/coverage.json 2>/dev/null; then
      local pct
      pct="$(jq -r '(.lineCoverage // empty) * 100 | floor' test-results/coverage.json 2>/dev/null || true)"
      if [[ -n "$pct" ]]; then
        log_info "Line coverage: ${pct}%"
        report_set coverage "${pct}%"
      fi
    else
      rm -f test-results/coverage.json
    fi
  fi
}

# _xcode_export_method : export of package (CICD_XCODE_EXPORT_METHOD).
_xcode_export_method() {
  local m="${CICD_XCODE_EXPORT_METHOD:-}"
  if [[ -z "$m" ]]; then
    case "$_XC_SIGNING" in developer-id|project) m=developer-id ;; *) m=none ;; esac
  fi
  validate_enum CICD_XCODE_EXPORT_METHOD "$m" "developer-id|none"
  printf '%s' "$m"
}

_xcode_package_formats() {
  local f out=""
  for f in ${CICD_XCODE_PACKAGE_FORMATS:-zip}; do
    validate_enum CICD_XCODE_PACKAGE_FORMATS "$f" "zip|dmg"
    out+=" $f"
  done
  [[ -n "$out" ]] || die_usage "CICD_XCODE_PACKAGE_FORMATS is empty (zip, dmg or both)."
  printf '%s' "${out# }"
}

# _xcode_should_notarize METHOD : whether package notarizes (CICD_APPLE_NOTARIZE),
# checked before the archive. Main shell only (sets the notary credentials).
_xcode_should_notarize() {
  local n="${CICD_APPLE_NOTARIZE:-auto}"
  validate_enum CICD_APPLE_NOTARIZE "$n" "auto|true|false"
  [[ "$n" != false ]] || return 1
  if [[ "$1" != developer-id ]]; then
    [[ "$n" != true ]] || die_pre "CICD_APPLE_NOTARIZE=true needs a Developer ID export (CICD_XCODE_SIGNING=developer-id or project)."
    return 1
  fi
  apple_notary_setup && return 0
  [[ "$n" != true ]] \
    || die_pre "CICD_APPLE_NOTARIZE=true without credentials: CICD_APPLE_API_KEY (+ CICD_APPLE_API_KEY_ID, CICD_APPLE_API_ISSUER_ID) or CICD_APPLE_ID + CICD_APPLE_APP_PASSWORD."
  log_warn "No notary credentials: the app will not be notarized and Gatekeeper will block it on other Macs."
  return 1
}

# _xcode_export_options METHOD OUTPUT : ExportOptions.plist.
_xcode_export_options() {
  local method="$1" out="$2" pair
  {
    printf '%s\n' '<?xml version="1.0" encoding="UTF-8"?>' \
      '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">' \
      '<plist version="1.0">' '<dict>'
    printf '  <key>method</key><string>%s</string>\n' "$method"
    printf '  <key>destination</key><string>export</string>\n'
    if [[ -n "$_APPLE_TEAM" ]]; then printf '  <key>teamID</key><string>%s</string>\n' "$_APPLE_TEAM"; fi
    if [[ "$_XC_SIGNING" == developer-id ]] || ((${#_APPLE_PROFILE_MAP[@]})); then
      printf '  <key>signingStyle</key><string>manual</string>\n'
      printf '  <key>signingCertificate</key><string>Developer ID Application</string>\n'
      if ((${#_APPLE_PROFILE_MAP[@]})); then
        printf '  <key>provisioningProfiles</key>\n  <dict>\n'
        for pair in "${_APPLE_PROFILE_MAP[@]}"; do
          printf '    <key>%s</key><string>%s</string>\n' "${pair%%=*}" "${pair#*=}"
        done
        printf '  </dict>\n'
      fi
    else
      printf '  <key>signingStyle</key><string>automatic</string>\n'
    fi
    printf '%s\n' '</dict>' '</plist>'
  } > "$out"
}

# _xcode_export ARCHIVE DIR METHOD : signed apps of the archive in DIR.
_xcode_export() {
  local archive="$1" dir="$2" method="$3" plist="${CICD_XCODE_EXPORT_OPTIONS:-}"
  if [[ -n "$plist" ]]; then
    validate_file CICD_XCODE_EXPORT_OPTIONS "$plist"
  else
    plist="$_XCODE_BUILD_DIR/ExportOptions.plist"
    _xcode_export_options "$method" "$plist"
  fi
  rm -rf "$dir"
  local -a auth=()
  mapfile -t auth < <(_xcode_auth_args)
  log_info "Export (${method})"
  run xcodebuild -exportArchive -archivePath "$archive" -exportPath "$dir" -exportOptionsPlist "$plist" "${auth[@]}"
}

# _xcode_distribute APP VERSION FORMATS NOTARIZE : disk image and/or zip of APP
# in .cicd/artifacts, notarized and stapled when NOTARIZE is true.
_xcode_distribute() {
  local app="$1" version="$2" formats="$3" notarize="$4" base dmg="" zip stapled=false
  base="$(basename "$app" .app)-${version}"
  if [[ " $formats " == *" dmg "* ]]; then
    dmg="$CICD_ARTIFACTS_DIR/${base}.dmg"
    apple_dmg "$app" "$dmg" "${CICD_XCODE_DMG_VOLUME_NAME:-}"
    if [[ -n "$_APPLE_IDENTITY" && ( "$_XC_SIGNING" == developer-id || "$_XC_SIGNING" == project ) ]]; then
      apple_codesign "$dmg"
    fi
    if [[ "$notarize" == true ]]; then
      apple_notarize "$dmg"
      apple_staple "$dmg"
    fi
    artifacts_add dmg "$dmg"
  fi
  if [[ " $formats " == *" zip "* ]]; then
    zip="$CICD_ARTIFACTS_DIR/${base}.zip"
    if [[ "$notarize" == true ]]; then
      # The notarization of the disk image also covers the app inside it.
      if [[ -n "$dmg" ]] && xcrun stapler staple "$app" >/dev/null 2>&1; then stapled=true; fi
      if [[ "$stapled" != true ]]; then
        _swift_zip "$app" "$zip"
        apple_notarize "$zip"
        apple_staple "$app"
      fi
    fi
    # Zipped after stapling: the ticket travels inside the app.
    _swift_zip "$app" "$zip"
    artifacts_add app "$zip"
  fi
  if [[ "$notarize" == true ]]; then apple_gatekeeper_check "$app"; fi
}

# _xcode_package : archive (MARKETING_VERSION and CURRENT_PROJECT_VERSION
# stamped), export, notarization and the apps (or other products) and their
# dSYMs in .cicd/artifacts.
_xcode_package() {
  _xcode_init
  _xcode_prepare_signing package
  local version="$CICD_ARTIFACT_VERSION" archive="$_XCODE_BUILD_DIR/${_XC_SCHEME}.xcarchive"
  local build method formats notarize=false f
  method="$(_xcode_export_method)"
  formats="$(_xcode_package_formats)"
  if _xcode_should_notarize "$method"; then notarize=true; fi
  build="$(_xcode_build_number)"
  rm -rf "$archive"
  log_info "Archive ${_XC_SCHEME}: MARKETING_VERSION=$(ver_core "$version") CURRENT_PROJECT_VERSION=${build}"
  _xcode_run archive -configuration "${CICD_XCODE_CONFIGURATION:-Release}" \
    -destination "${CICD_XCODE_DESTINATION:-generic/platform=macOS}" -archivePath "$archive" \
    "MARKETING_VERSION=$(ver_core "$version")" "CURRENT_PROJECT_VERSION=${build}" "$@"
  [[ -d "$archive/Products" ]] || die "xcodebuild archive did not create ${archive}/Products."

  local -a apps=()
  if [[ "$method" != none ]]; then
    _xcode_export "$archive" "$_XCODE_BUILD_DIR/export" "$method"
    mapfile -t apps < <(find "$_XCODE_BUILD_DIR/export" -maxdepth 1 -name '*.app' 2>/dev/null | sort)
    ((${#apps[@]})) || die "The export has no app (CICD_XCODE_EXPORT_METHOD=none packages the products of the archive)."
  else
    mapfile -t apps < <(find "$archive/Products/Applications" -maxdepth 1 -name '*.app' 2>/dev/null | sort)
  fi
  if ((${#apps[@]})); then
    for f in "${apps[@]}"; do
      _xcode_distribute "$f" "$version" "$formats" "$notarize"
    done
  else
    _swift_zip "$archive/Products" "$CICD_ARTIFACTS_DIR/${_XC_SCHEME}-${version}.zip"
    artifacts_add zip "$CICD_ARTIFACTS_DIR/${_XC_SCHEME}-${version}.zip"
  fi
  if [[ -n "$(find "$archive/dSYMs" -mindepth 1 -maxdepth 1 2>/dev/null)" ]]; then
    _swift_zip "$archive/dSYMs" "$CICD_ARTIFACTS_DIR/${_XC_SCHEME}-${version}-dSYMs.zip"
    artifacts_add dsym "$CICD_ARTIFACTS_DIR/${_XC_SCHEME}-${version}-dSYMs.zip"
  fi
  report_set build_number "$build"
  report_set notarized "$notarize"
}

# --- SwiftPM -----------------------------------------------------------------
_spm_args() {
  require_cmd swift
  [[ -n "${CICD_SWIFTPM_CACHE:-}" ]] && printf '%s\n' --cache-path "$CICD_SWIFTPM_CACHE/spm"
  return 0
}

_spm_build() {
  local -a common=()
  mapfile -t common < <(_spm_args)
  run swift build "${common[@]}" "$@"
}

_spm_test() {
  local -a common=()
  mapfile -t common < <(_spm_args)
  mkdir -p test-results
  local -a args=(--parallel --xunit-output test-results/junit.xml)
  _swift_coverage && args+=(--enable-code-coverage)
  run swift test "${common[@]}" "${args[@]}" "$@"
}

_SPM_MANIFEST=""

# _spm_manifest : file with the manifest of the package as JSON (swift package
# dump-package: evaluates Package.swift without resolving the dependencies).
_spm_manifest() {
  if [[ -z "$_SPM_MANIFEST" ]]; then
    require_cmd swift "Swift packages need a Swift toolchain: the swift runner image or a Mac."
    _SPM_MANIFEST="$(tmp_file)"
    swift package dump-package > "$_SPM_MANIFEST" || die_pre "swift package dump-package failed: check Package.swift."
  fi
  printf '%s' "$_SPM_MANIFEST"
}

# _spm_products KIND : names of the products of KIND (executable or library).
_spm_products() {
  jq -r --arg k "$1" '.products[]? | select((.type | type) == "object" and (.type | has($k))) | .name' "$(_spm_manifest)"
}

# _spm_identity : "<scope> <name>" of the library in a Swift registry.
_spm_identity() {
  local scope="${CICD_SWIFT_REGISTRY_SCOPE:-${CTX_OWNER,,}}" name="${CICD_SWIFT_REGISTRY_NAME:-}"
  [[ -n "$name" ]] || name="$(jq -r '.name // empty' "$(_spm_manifest)")"
  require_value "CICD_SWIFT_REGISTRY_SCOPE (scope of the library in the Swift registry)" "$scope"
  validate_regex CICD_SWIFT_REGISTRY_SCOPE "$scope" '^[A-Za-z0-9][A-Za-z0-9-]{0,38}$' 'letters, digits and dashes, up to 39'
  validate_regex CICD_SWIFT_REGISTRY_NAME "$name" '^[A-Za-z0-9][A-Za-z0-9_-]{0,99}$' 'letters, digits, dashes and underscores, up to 100'
  printf '%s %s' "$scope" "$name"
}

# _spm_source_archive OUT TOP : the source archive a Swift registry distributes
# (SE-0292): the package directory inside TOP/, without build products, CI
# state or version control.
_spm_source_archive() {
  local out="$1" top="$2" stage abs
  require_cmd zip
  stage="$(tmp_dir)"
  mkdir -p "$stage/$top" "$(dirname "$out")"
  tar -C . --exclude=./.build --exclude=./.swiftpm --exclude=./.cicd --exclude=./.git \
    --exclude=./test-results --exclude=./dist -cf - . | tar -C "$stage/$top" -xf -
  abs="$(cd "$(dirname "$out")" && pwd)/$(basename "$out")"
  rm -f "$abs"
  (cd "$stage" && run zip -qry "$abs" "$top")
}

# _spm_source_package : source archive of the libraries in .cicd/artifacts.
_spm_source_package() {
  local scope name out
  _spm_manifest >/dev/null
  read -r scope name <<< "$(_spm_identity)"
  out="$CICD_ARTIFACTS_DIR/${name}-${CICD_ARTIFACT_VERSION}.zip"
  _spm_source_archive "$out" "$name"
  artifacts_add swift-source "$out"
  log_info "Source archive of ${scope}.${name} ${CICD_ARTIFACT_VERSION} (Swift registry: 'cicd publish codeartifact')"
}

# _spm_registry_publish URL TOKEN : publishes the libraries of the package to
# the Swift registry at URL (SE-0292: PUT /{scope}/{name}/{version} with the
# source archive). A version the registry already has is skipped.
_spm_registry_publish() {
  local url="${1%/}" token="$2" scope name version="$CICD_ARTIFACT_VERSION" archive endpoint
  _spm_manifest >/dev/null
  read -r scope name <<< "$(_spm_identity)"
  [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]] \
    || die_pre "Swift registries need SemVer versions (major.minor.patch[-prerelease]), not '${version}'."
  archive="$CICD_ARTIFACTS_DIR/${name}-${version}.zip"
  if [[ ! -f "$archive" ]]; then _spm_source_package; fi
  endpoint="${url}/${scope}/${name}/${version}"
  log_info "Swift registry: ${scope}.${name} ${version} -> ${url}"
  report_set package "${scope}.${name}@${version}"
  report_set published_version "$version"
  if is_dry_run; then
    log_warn "Dry-run: the package was not published."
    return 0
  fi
  require_cmd curl
  local auth body status
  auth="$(tmp_file)"
  body="$(tmp_file)"
  printf 'Authorization: Bearer %s\n' "$token" > "$auth"
  status="$(curl -sS --retry 3 -X PUT -o "$body" -w '%{http_code}' -H "@${auth}" \
    -H "Accept: application/vnd.swift.registry.v1+json" \
    -F "source-archive=@${archive};type=application/zip" "$endpoint")" || status=000
  case "$status" in
    201|202) log_success "Published ${scope}.${name} ${version}$([[ "$status" == 202 ]] && echo ' (the registry processes it asynchronously)')" ;;
    409)
      log_warn "${scope}.${name} ${version} is already in the registry: nothing to publish."
      report_set skipped "already published" ;;
    *) die "The Swift registry answered HTTP ${status} to PUT ${endpoint}: $(head -c 500 "$body" 2>/dev/null)" ;;
  esac
}

# _spm_package : release build of the executable products, zipped with their
# resource bundles, and the source archive of the libraries.
_spm_package() {
  local -a common=() archs=() products=()
  local a arch bin p out stage
  mapfile -t common < <(_spm_args)
  for a in ${CICD_SWIFT_ARCHS:-}; do archs+=(--arch "$a"); done
  _spm_manifest >/dev/null
  if [[ -n "$(_spm_products library)" ]]; then _spm_source_package; fi
  mapfile -t products < <(_spm_products executable)
  if ((${#products[@]} == 0)); then
    log_info "No executable products to build."
    return 0
  fi
  run swift build -c release "${common[@]}" "${archs[@]}" "$@"
  bin="$(swift build -c release "${common[@]}" "${archs[@]}" --show-bin-path)"
  if ((${#archs[@]} > 2)); then arch=universal; else arch="${CICD_SWIFT_ARCHS:-$(uname -m)}"; fi
  stage="$(tmp_dir)/${CTX_REPO_SLUG}-${CICD_ARTIFACT_VERSION}"
  mkdir -p "$stage"
  for p in "${products[@]}"; do
    [[ -f "$bin/$p" ]] || die "Executable '${p}' not found in ${bin}."
    cp "$bin/$p" "$stage/"
  done
  find "$bin" -maxdepth 1 \( -name '*.bundle' -o -name '*.resources' \) -exec cp -R {} "$stage/" \;
  out="$CICD_ARTIFACTS_DIR/${CTX_REPO_SLUG}-${CICD_ARTIFACT_VERSION}-$(uname -s | tr '[:upper:]' '[:lower:]')-${arch// /-}.zip"
  _swift_zip "$stage" "$out"
  artifacts_add zip "$out"
}

# --- operations --------------------------------------------------------------
# _swift_require_macos : Xcode projects build, test and package only on macOS
# (Xcode and the Apple SDKs do not exist in the Linux runner images). Swift
# packages need a Swift toolchain (the swift runner images, or a Mac). version,
# release and publish work anywhere.
_swift_require_macos() {
  local os where
  [[ "$(_swift_mode)" == spm ]] && { _spm_require; return; }
  os="$(uname -s)"
  [[ "$os" == Darwin ]] && return 0
  where="a ${os} machine"
  [[ -f /.dockerenv ]] && where="a container of a runner image (${os})"
  die_pre "Xcode projects need macOS (Xcode and the Apple SDKs only run there), and this is ${where}. They cannot run in Docker: use a macOS runner ('runs-on: macos-26') with 'image: native' in the cicd action, or run cicd on a Mac. Swift packages without an Xcode project build in the swift runner image."
}

_spm_require() {
  has_cmd swift || die_pre "Swift packages need a Swift toolchain: use the swift runner image ('image: swift:6.2' in the cicd action) or a Mac."
}

tech_swift_build() { _swift_require_macos; if [[ "$(_swift_mode)" == xcode ]]; then _xcode_build "$@"; else _spm_build "$@"; fi; }
tech_swift_test() { _swift_require_macos; if [[ "$(_swift_mode)" == xcode ]]; then _xcode_test "$@"; else _spm_test "$@"; fi; }
tech_swift_package() { _swift_require_macos; if [[ "$(_swift_mode)" == xcode ]]; then _xcode_package "$@"; else _spm_package "$@"; fi; }

# Swift is analyzed by the commercial editions of SonarQube (Developer+).
tech_swift_sonar() {
  CICD_SONAR_EXCLUSIONS="${CICD_SONAR_EXCLUSIONS:-**/.build/**,**/*.xcresult/**,**/Pods/**,test-results/**,.cicd/**}" \
    sonar_cli_scan
}

# Swift packages with libraries: the Swift registry of the CodeArtifact
# repository. Apps and executables: generic package with the zips of package.
tech_swift_publish_codeartifact() {
  if [[ "$(_swift_mode)" == spm ]] && _spm_manifest >/dev/null && [[ -n "$(_spm_products library)" ]]; then
    ca_token
    _spm_registry_publish "$(ca_endpoint swift "$1")" "$CODEARTIFACT_AUTH_TOKEN"
  else
    tech_make_publish_codeartifact "$@"
  fi
}

# tech_swift_install : the Swift package in INSTALL_REPOSITORY/swift/<name>/<version>/<name>
# (without build products, CI state or version control). SwiftPM names a local
# package after the last component of its path, so the package keeps its name.
tech_swift_install() {
  [[ "$(_swift_mode)" == spm ]] || die_pre "Only Swift packages (Package.swift) can be installed: an Xcode project is an application."
  local name dest
  name="$(jq -r '.name // empty' "$(_spm_manifest)")"
  require_value "name of the package in Package.swift" "$name"
  dest="$INSTALL_REPOSITORY/swift/${name}/${CICD_ARTIFACT_VERSION}/${name}"
  rm -rf "$dest"
  mkdir -p "$dest"
  tar -C . --exclude=./.build --exclude=./.swiftpm --exclude=./.cicd --exclude=./.git \
    --exclude=./test-results --exclude=./dist -cf - . | tar -C "$dest" -xmf -
  _install_done "$dest" "Package.swift: .package(path: \"${dest}\")"
}
