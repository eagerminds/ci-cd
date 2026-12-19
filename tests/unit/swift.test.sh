# shellcheck shell=bash
# Swift adapter, with mocked xcodebuild, xcbeautify, xcrun and swift.

# _xcode_project [MARKETING_VERSION...] : Demo.xcodeproj with one build
# configuration per version.
_xcode_project() {
  mkdir -p Demo.xcodeproj
  {
    echo '// !$*UTF8*$!'
    local v
    for v in "$@"; do
      printf '\t\t\t\tMARKETING_VERSION = %s;\n\t\t\t\tCURRENT_PROJECT_VERSION = 1;\n' "$v"
    done
  } > Demo.xcodeproj/project.pbxproj
}

# Mocked xcodebuild: -list prints the schemes in XCODE_SCHEMES; archive
# creates an archive with an app and its dSYM; test creates the result bundle.
_mock_xcode() {
  mock uname 'echo Darwin'
  # shellcheck disable=SC2016
  mock xcodebuild '
args=("$@")
for ((i = 0; i < ${#args[@]}; i++)); do
  case "${args[i]}" in
    -exportArchive) export_archive=1 ;;
    -exportPath) export_path="${args[i+1]}" ;;
    -exportOptionsPlist) export_options="${args[i+1]}" ;;
    -list) printf "{\"project\":{\"name\":\"Demo\",\"schemes\":[%s]}}\n" "${XCODE_SCHEMES:-\"Demo\"}"; exit 0 ;;
    -version) echo "Xcode 26.6"; exit 0 ;;
    -archivePath) archive="${args[i+1]}" ;;
    -resultBundlePath) bundle="${args[i+1]}" ;;
  esac
done
if [[ -n "${export_archive:-}" ]]; then
  mkdir -p "$export_path/Demo.app/Contents/MacOS"
  echo signed > "$export_path/Demo.app/Contents/MacOS/Demo"
  cp "$export_options" "$TEST_TMP/ExportOptions.plist"
  exit 0
fi
if [[ -n "${archive:-}" ]]; then
  mkdir -p "$archive/Products/Applications/Demo.app/Contents/MacOS" "$archive/dSYMs/Demo.app.dSYM"
  echo bin > "$archive/Products/Applications/Demo.app/Contents/MacOS/Demo"
  echo dsym > "$archive/dSYMs/Demo.app.dSYM/info"
fi
if [[ -n "${bundle:-}" ]]; then mkdir -p "$bundle"; fi
echo "** BUILD SUCCEEDED **"
exit "${XCODEBUILD_EXIT:-0}"'
  # shellcheck disable=SC2016
  mock xcbeautify '
[[ "${1:-}" == --version ]] && { echo 2.30.1; exit 0; }
while (($#)); do
  case "$1" in --report-path) dir="$2"; shift ;; esac
  shift
done
cat
if [[ -n "${dir:-}" ]]; then mkdir -p "$dir" && echo "<testsuites/>" > "$dir/junit.xml"; fi'
  # shellcheck disable=SC2016
  mock xcrun '
case "$1 $2" in
  "notarytool submit") printf "{\"id\":\"sub-%s\",\"status\":\"%s\"}\n" "$(basename "$3")" "${NOTARY_STATUS:-Accepted}" ;;
  "notarytool log") echo "notary log: The signature does not include a secure timestamp." ;;
  "stapler staple")
    # STAPLE_APP_FAIL_ONCE: the first staple of an app fails (no ticket yet).
    if [[ "$3" == *.app && -n "${STAPLE_APP_FAIL_ONCE:-}" && ! -f "$TEST_TMP/stapled" ]]; then
      touch "$TEST_TMP/stapled"; exit 65
    fi ;;
  *) echo "{\"lineCoverage\":0.8123}" ;;
esac'
}

# Mocked signing tools of macOS and the secrets of a Developer ID team.
_mock_signing() {
  _mock_xcode
  # shellcheck disable=SC2016
  mock security '
case "$1" in
  list-keychains) [[ " $* " == *" -s "* ]] || echo "    \"/Users/runner/Library/Keychains/login.keychain-db\"" ;;
  find-identity)
    [[ -n "${NO_IDENTITY:-}" ]] || echo "  1) 0123456789ABCDEF0123456789ABCDEF01234567 \"Developer ID Application: Eager Minds SL (TEAM123456)\""
    echo "     1 valid identities found" ;;
  cms) cat "$TEST_TMP/profile.plist" ;;
esac'
  # shellcheck disable=SC2016
  mock hdiutil 'touch "${@: -1}"'
  mock codesign
  mock spctl 'echo "accepted source=Notarized Developer ID" >&2'
  export CICD_APPLE_CERTIFICATE_P12 CICD_APPLE_CERTIFICATE_PASSWORD=p12-secret-pass
  CICD_APPLE_CERTIFICATE_P12="$(printf 'fake-p12-bytes' | base64)"
  export CICD_APPLE_API_KEY=$'-----BEGIN PRIVATE KEY-----\nMIGTAgEAMBMGByqGSM49\n-----END PRIVATE KEY-----'
  export CICD_APPLE_API_KEY_ID=ABC123DEFG CICD_APPLE_API_ISSUER_ID=69a6de7e-0000-47e3-e053-5b8c7c11a4d1
}

_calls() { grep -cF -- "$1" "$MOCK_LOG" || true; }

# _signed_project : Xcode project, committed, in run 12 of main.
_signed_project() {
  _mock_signing
  _xcode_project 1.0
  commit_all
  github_env 12
}

test_swift_detects_xcode_and_spm_projects() {
  load_lib
  _xcode_project 1.0
  tech_swift_detect || fail "Xcode project not detected"
  assert_eq "$(_swift_mode)" "xcode"
  rm -rf Demo.xcodeproj
  echo '// swift-tools-version:6.0' > Package.swift
  tech_swift_detect || fail "Swift package not detected"
  assert_eq "$(_swift_mode)" "spm"
}

test_swift_wins_over_a_tooling_makefile_and_package_json() {
  load_lib
  _xcode_project 1.0
  echo 'build:' > Makefile
  echo '{"name":"tooling"}' > package.json
  tech_detect
  assert_eq "$CICD_TECH_DETECTED" "swift"
}

test_swift_version_from_marketing_version() {
  load_lib
  # The app target and a test target with the Xcode default 1.0.
  _xcode_project 2.3 2.3 1.0
  assert_eq "$(tech_swift_version_source)" "descriptor"
  assert_eq "$(tech_swift_version_get 2>/dev/null)" "2.3.0"
}

test_swift_version_from_xcconfig() {
  load_lib
  _xcode_project
  mkdir -p Config
  printf 'MARKETING_VERSION = 4.1.2 // app version\n' > Config/Base.xcconfig
  assert_eq "$(tech_swift_version_get)" "4.1.2"
  tech_swift_version_set 4.2.0 2>/dev/null
  assert_contains "$(cat Config/Base.xcconfig)" "MARKETING_VERSION = 4.2.0 // app version"
}

test_swift_version_set_unifies_targets() {
  load_lib
  _xcode_project 2.3 1.0
  tech_swift_version_set 2.4.0 2>/dev/null
  assert_eq "$(grep -c 'MARKETING_VERSION = 2.4.0;' Demo.xcodeproj/project.pbxproj)" "2"
  assert_contains "$(cat Demo.xcodeproj/project.pbxproj)" "CURRENT_PROJECT_VERSION = 1;"
}

test_swift_package_without_version_uses_tags() {
  load_lib
  echo '// swift-tools-version:6.0' > Package.swift
  assert_eq "$(tech_swift_version_source)" "tag"
}

test_swift_release_commits_marketing_version() {
  # Released 1.3 (MARKETING_VERSION = 1.3, test target 1.0): the next release
  # is 1.3.1, written in every target.
  _xcode_project 1.3 1.0
  commit_all
  git tag -a v1.3.0 -m r
  git commit -q --allow-empty -m next
  github_env 5
  export CICD_RELEASE_PUSH=false
  run_cicd release
  assert_status 0
  assert_eq "$(git describe --tags --abbrev=0)" "v1.3.1"
  assert_eq "$(git show v1.3.1:Demo.xcodeproj/project.pbxproj | grep -c 'MARKETING_VERSION = 1.3.1;')" "2"
}

test_swift_xcode_build_and_test() {
  _mock_xcode
  _xcode_project 1.0
  commit_all
  github_env 3
  run_cicd build
  assert_status 0
  assert_contains "$(cat "$MOCK_LOG")" "xcodebuild -project Demo.xcodeproj -scheme Demo"
  assert_contains "$(cat "$MOCK_LOG")" "build -configuration Release -destination generic/platform=macOS"
  assert_contains "$(cat "$MOCK_LOG")" "CODE_SIGN_IDENTITY=-"
  assert_contains "$(cat "$MOCK_LOG")" "-skipMacroValidation"
  run_cicd test
  assert_status 0
  assert_contains "$(cat "$MOCK_LOG")" "test -destination platform=macOS -resultBundlePath test-results/Demo.xcresult -enableCodeCoverage YES"
  assert_contains "$(cat "$MOCK_LOG")" "xcbeautify --renderer github-actions --report junit --report-path test-results"
  assert_file test-results/junit.xml
  assert_contains "$ERR" "Line coverage: 81%"
}

test_swift_xcode_test_failure_fails() {
  _mock_xcode
  _xcode_project 1.0
  commit_all
  export XCODEBUILD_EXIT=65
  run_cicd test
  [[ "$STATUS" != 0 ]] || fail "a failing xcodebuild test must fail the operation"
}

test_swift_xcode_signing_none_and_workspace() {
  _mock_xcode
  _xcode_project 1.0
  mkdir -p Demo.xcworkspace
  commit_all
  export CICD_XCODE_SIGNING=none
  run_cicd build
  assert_status 0
  assert_contains "$(cat "$MOCK_LOG")" "xcodebuild -workspace Demo.xcworkspace -scheme Demo"
  assert_contains "$(cat "$MOCK_LOG")" "CODE_SIGNING_ALLOWED=NO"
  assert_not_contains "$(cat "$MOCK_LOG")" "CODE_SIGN_IDENTITY"
}

test_swift_xcode_ambiguous_scheme_fails() {
  _mock_xcode
  _xcode_project 1.0
  commit_all
  export XCODE_SCHEMES='"App","Tools"'
  run_cicd build
  assert_status 3
  assert_contains "$ERR" "CICD_XCODE_SCHEME"
  export CICD_XCODE_SCHEME=App
  run_cicd build
  assert_status 0
  assert_contains "$(cat "$MOCK_LOG")" "-scheme App"
}

test_swift_xcode_package_stamps_version_and_zips_app() {
  _mock_xcode
  _xcode_project 2.0
  commit_all
  github_env 57
  run_cicd package
  assert_status 0
  assert_contains "$(cat "$MOCK_LOG")" "archive -configuration Release"
  assert_contains "$(cat "$MOCK_LOG")" "MARKETING_VERSION=2.0.1 CURRENT_PROJECT_VERSION=57"
  local app
  app="$(find .cicd/artifacts -name "Demo-2.0.1-dev.57.zip" ! -name "*-dSYMs.zip")"
  assert_contains "$(unzip -l "$app")" "Demo.app/Contents/MacOS/Demo"
  ls .cicd/artifacts/Demo-2.0.1-dev.57-dSYMs.zip >/dev/null || fail "dSYMs zip expected"
  assert_contains "$(cat .cicd/artifacts/MANIFEST)" "app"
  assert_contains "$(cat .cicd/artifacts/MANIFEST)" "dsym"
  # The project files are not modified.
  assert_eq "$(git status --porcelain -- Demo.xcodeproj)" ""
}

test_swift_spm_build_test_and_cache() {
  mock uname 'echo Darwin'
  mock swift
  echo '// swift-tools-version:6.0' > Package.swift
  commit_all
  export CICD_SWIFTPM_CACHE="$TEST_TMP/cache"
  run_cicd build
  assert_status 0
  assert_contains "$(cat "$MOCK_LOG")" "swift build --cache-path $TEST_TMP/cache/spm"
  run_cicd test
  assert_status 0
  assert_contains "$(cat "$MOCK_LOG")" "swift test --cache-path $TEST_TMP/cache/spm --parallel --xunit-output test-results/junit.xml --enable-code-coverage"
}

test_swift_spm_package_executables() {
  # shellcheck disable=SC2016
  mock uname 'echo Darwin'
  mock swift '
case "$*" in
  "package dump-package") echo "{\"name\":\"Demo\",\"products\":[{\"name\":\"democli\",\"type\":{\"executable\":null}},{\"name\":\"DemoKit\",\"type\":{\"library\":[\"automatic\"]}}]}" ;;
  *--show-bin-path*) echo "$TEST_TMP/bin-out" ;;
  "build -c release"*) mkdir -p "$TEST_TMP/bin-out/Demo_democli.resources" && echo exe > "$TEST_TMP/bin-out/democli" ;;
esac'
  echo '// swift-tools-version:6.0' > Package.swift
  commit_all
  git tag -a v1.0.0 -m r
  git commit -q --allow-empty -m next
  github_env 8
  export CICD_SWIFT_ARCHS="arm64 x86_64"
  run_cicd package
  assert_status 0
  assert_contains "$(cat "$MOCK_LOG")" "swift build -c release --arch arm64 --arch x86_64"
  local zip
  zip="$(ls .cicd/artifacts/demo-app-1.0.1-dev.8-darwin-universal.zip)"
  assert_contains "$(unzip -l "$zip")" "democli"
  assert_contains "$(unzip -l "$zip")" "Demo_democli.resources"
  assert_file .cicd/artifacts/Demo-1.0.1-dev.8.zip "source archive of the library"
}

# _spm_library [VERSION_FILE] : Swift package with one library on Linux.
_spm_library() {
  mock uname 'echo Linux'
  mock swift '[[ "$*" == "package dump-package" ]] && echo "{\"name\":\"OrdersClient\",\"products\":[{\"name\":\"OrdersClient\",\"type\":{\"library\":[\"automatic\"]}}]}"; exit 0'
  echo '// swift-tools-version:6.0' > Package.swift
  mkdir -p Sources/OrdersClient Tests/OrdersClientTests .build/debug
  echo 'public struct Client {}' > Sources/OrdersClient/Client.swift
  echo 'import XCTest' > Tests/OrdersClientTests/ClientTests.swift
  echo obj > .build/debug/Client.o
  [[ -z "${1:-}" ]] || echo "$1" > VERSION
  echo .build/ > .gitignore
  commit_all
}

test_swift_spm_library_packages_its_source_archive() {
  _spm_library
  git tag -a v1.0.0 -m r
  github_env 8
  github_tag v1.0.0
  run_cicd package
  assert_status 0
  assert_eq "$(unzip -Z1 .cicd/artifacts/OrdersClient-1.0.0.zip | sort | tr '\n' ' ')" \
    "OrdersClient/ OrdersClient/.gitignore OrdersClient/Package.swift OrdersClient/Sources/ OrdersClient/Sources/OrdersClient/ OrdersClient/Sources/OrdersClient/Client.swift OrdersClient/Tests/ OrdersClient/Tests/OrdersClientTests/ OrdersClient/Tests/OrdersClientTests/ClientTests.swift "
  assert_contains "$(cat .cicd/artifacts/MANIFEST)" "swift-source"
}

test_swift_spm_builds_and_tests_on_linux() {
  _spm_library
  run_cicd build
  assert_status 0
  assert_called "swift build"
  run_cicd test
  assert_status 0
  assert_called "swift test --parallel --xunit-output test-results/junit.xml --enable-code-coverage"
}

test_swift_spm_version_from_the_version_file() {
  _spm_library 1.3.0-dev.57
  github_env 57
  run_cicd version
  assert_status 0
  assert_eq "$OUT" "1.3.0-dev.57"
  run_cicd version --field project
  assert_eq "$OUT" "1.3.0-dev.57" "the VERSION file is the descriptor"
}

_mock_aws_swift() {
  mock aws '
case "$1 $2" in
  "sts get-caller-identity") echo "arn:aws:sts::123456789012:assumed-role/ci/s" ;;
  "codeartifact get-authorization-token") echo "SECRET-CA-TOKEN-123" ;;
  "codeartifact get-repository-endpoint") echo "https://eagerminds-123456789012.d.codeartifact.eu-west-1.amazonaws.com/${10}/libs/" ;;
esac'
}

test_swift_spm_publish_codeartifact_to_the_swift_registry() {
  _spm_library
  git tag -a v1.2.0 -m r
  github_env 9
  github_tag v1.2.0
  aws_env
  _mock_aws_swift
  mock curl '
[[ "$*" == *token.actions.example* ]] && { echo "{\"value\":\"header.payload.signature\"}"; exit 0; }
out="" ; for a in "$@"; do [[ "$prev" == -o ]] && out="$a"; [[ "$prev" == -H && "$a" == @* ]] && cp "${a#@}" "$TEST_TMP/auth"; prev="$a"; done
echo "{}" > "$out"; printf 201'
  export CICD_CODEARTIFACT_DOMAIN=eagerminds
  run_cicd publish codeartifact --repository swift-libs
  assert_status 0
  assert_called "aws codeartifact get-repository-endpoint --domain eagerminds --domain-owner 123456789012 --repository swift-libs --format swift"
  assert_called "-F source-archive=@$TEST_TMP/project/.cicd/artifacts/OrdersClient-1.2.0.zip;type=application/zip https://eagerminds-123456789012.d.codeartifact.eu-west-1.amazonaws.com/swift/libs/eagerminds/OrdersClient/1.2.0"
  assert_called "-X PUT"
  assert_eq "$(cat "$TEST_TMP/auth")" "Authorization: Bearer SECRET-CA-TOKEN-123"
  assert_not_called "SECRET-CA-TOKEN-123"
  assert_contains "$ERR" "Published eagerminds.OrdersClient 1.2.0"
}

test_swift_spm_publish_skips_a_published_version() {
  _spm_library
  github_env 9
  aws_env
  _mock_aws_swift
  mock curl '[[ "$*" == *token.actions.example* ]] && { echo "{\"value\":\"header.payload.signature\"}"; exit 0; }
for a in "$@"; do [[ "$prev" == -o ]] && echo "{\"detail\":\"exists\"}" > "$a"; prev="$a"; done; printf 409'
  export CICD_CODEARTIFACT_DOMAIN=eagerminds CICD_SWIFT_REGISTRY_SCOPE=eagerminds-mobile CICD_SWIFT_REGISTRY_NAME=orders-client
  run_cicd publish codeartifact --repository swift-libs
  assert_status 0
  assert_called "/swift/libs/eagerminds-mobile/orders-client/0.0.1-dev.9"
  assert_contains "$ERR" "eagerminds-mobile.orders-client 0.0.1-dev.9 is already in the registry"
}

test_swift_spm_publish_fails_with_the_registry_error() {
  _spm_library
  github_env 9
  aws_env
  _mock_aws_swift
  mock curl '[[ "$*" == *token.actions.example* ]] && { echo "{\"value\":\"header.payload.signature\"}"; exit 0; }
for a in "$@"; do [[ "$prev" == -o ]] && echo "invalid archive" > "$a"; prev="$a"; done; printf 422'
  export CICD_CODEARTIFACT_DOMAIN=eagerminds
  run_cicd publish codeartifact --repository swift-libs
  assert_status 1
  assert_contains "$ERR" "HTTP 422"
  assert_contains "$ERR" "invalid archive"
}

test_swift_build_and_test_stay_adhoc_with_a_certificate() {
  _signed_project
  run_cicd build
  assert_status 0
  assert_called "CODE_SIGN_IDENTITY=-"
  assert_not_called "security"
}

test_swift_developer_id_package_signs_exports_and_notarizes() {
  _signed_project
  run_cicd package
  assert_status 0
  # Temporary keychain with the certificate, removed at exit.
  assert_called "security create-keychain -p"
  assert_called "security import"
  assert_called "-P p12-secret-pass"
  assert_called "security delete-keychain"
  assert_eq "$(grep -F 'security list-keychains -d user -s' "$MOCK_LOG" | tail -n1)" \
    "security list-keychains -d user -s /Users/runner/Library/Keychains/login.keychain-db"
  # Archive signed with Developer ID and hardened runtime, then exported.
  assert_called "CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=Developer ID Application DEVELOPMENT_TEAM=TEAM123456 ENABLE_HARDENED_RUNTIME=YES OTHER_CODE_SIGN_FLAGS=--timestamp PROVISIONING_PROFILE_SPECIFIER="
  assert_called "xcodebuild -exportArchive -archivePath .build/xcode/Demo.xcarchive -exportPath .build/xcode/export"
  local options
  options="$(cat "$TEST_TMP/ExportOptions.plist")"
  assert_contains "$options" "<key>method</key><string>developer-id</string>"
  assert_contains "$options" "<key>teamID</key><string>TEAM123456</string>"
  assert_contains "$options" "<key>signingCertificate</key><string>Developer ID Application</string>"
  # Notarized with the API key and stapled.
  assert_called "--key-id ABC123DEFG --issuer 69a6de7e-0000-47e3-e053-5b8c7c11a4d1 --wait"
  assert_called "xcrun stapler staple .build/xcode/export/Demo.app"
  assert_eq "$(_calls 'notarytool submit')" "1"
  local zip
  zip="$(find .cicd/artifacts -name 'Demo-1.0.1-dev.12.zip' ! -name '*-dSYMs.zip')"
  assert_contains "$(unzip -p "$zip" Demo.app/Contents/MacOS/Demo)" "signed"
  assert_contains "$(cat .cicd/reports/*.json)" '"notarized"'
  # No secret in the logs, and the key file is gone.
  assert_not_contains "$ERR" "p12-secret-pass"
  assert_not_contains "$ERR" "MIGTAgEAMBMGByqGSM49"
  assert_not_contains "$ERR" "$CICD_APPLE_CERTIFICATE_P12"
  local key
  key="$(grep -oE -- '--key [^ ]+' "$MOCK_LOG" | head -n1 | cut -d' ' -f2)"
  [[ -n "$key" ]] || fail "notarytool --key expected"
  assert_no_file "$key"
}

test_swift_notarization_rejected_fails_with_the_log() {
  _signed_project
  export NOTARY_STATUS=Invalid
  run_cicd package
  [[ "$STATUS" != 0 ]] || fail "a rejected notarization must fail"
  assert_contains "$ERR" "Invalid"
  assert_contains "$ERR" "secure timestamp"
  assert_called "notarytool log sub-"
  assert_called "security delete-keychain"
}

test_swift_dmg_and_zip_are_notarized_once() {
  _signed_project
  export CICD_XCODE_PACKAGE_FORMATS="dmg zip"
  run_cicd package
  assert_status 0
  assert_called "hdiutil create -quiet -volname Demo -srcfolder"
  assert_called "codesign --force --timestamp --sign 0123456789ABCDEF0123456789ABCDEF01234567 --keychain"
  assert_eq "$(_calls 'notarytool submit')" "1"
  assert_called "notarytool submit $PWD/.cicd/artifacts/Demo-1.0.1-dev.12."
  assert_called "stapler staple $PWD/.cicd/artifacts/Demo-1.0.1-dev.12."
  ls .cicd/artifacts/Demo-1.0.1-dev.12.dmg >/dev/null || fail "dmg expected"
  assert_contains "$(cat .cicd/artifacts/MANIFEST)" "dmg"
}

test_swift_zip_is_notarized_when_the_dmg_ticket_cannot_be_stapled_to_the_app() {
  _signed_project
  export CICD_XCODE_PACKAGE_FORMATS="dmg zip" STAPLE_APP_FAIL_ONCE=1
  run_cicd package
  assert_status 0
  # The disk image, then the zip of the app.
  assert_eq "$(_calls 'notarytool submit')" "2"
  assert_called "xcrun stapler staple .build/xcode/export/Demo.app"
}

test_swift_provisioning_profiles_are_mapped_and_removed() {
  _signed_project
  cat > "$TEST_TMP/profile.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0">
<dict>
	<key>Entitlements</key>
	<dict>
		<key>com.apple.application-identifier</key>
		<string>TEAM123456.tech.eagerminds.demo</string>
	</dict>
	<key>Name</key>
	<string>Demo Developer ID</string>
	<key>UUID</key>
	<string>1111-2222-3333</string>
</dict>
</plist>
PLIST
  export CICD_APPLE_PROVISIONING_PROFILES
  CICD_APPLE_PROVISIONING_PROFILES="$(printf 'profile-bytes' | base64)"
  run_cicd package
  assert_status 0
  assert_contains "$ERR" "Provisioning profile 'Demo Developer ID' for tech.eagerminds.demo"
  assert_contains "$(cat "$TEST_TMP/ExportOptions.plist")" "<key>tech.eagerminds.demo</key><string>1111-2222-3333</string>"
  assert_not_called "PROVISIONING_PROFILE_SPECIFIER="
  assert_no_file "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles/1111-2222-3333.provisionprofile"
  assert_no_file "$HOME/Library/MobileDevice/Provisioning Profiles/1111-2222-3333.provisionprofile"
}

test_swift_without_notary_credentials() {
  _signed_project
  unset CICD_APPLE_API_KEY CICD_APPLE_API_KEY_ID CICD_APPLE_API_ISSUER_ID
  run_cicd package
  assert_status 0
  assert_contains "$ERR" "will not be notarized"
  assert_not_called "notarytool"
  # Required: fails before archiving.
  : > "$MOCK_LOG"
  export CICD_APPLE_NOTARIZE=true
  run_cicd package
  assert_status 3
  assert_not_called " archive "
}

test_swift_notarization_with_apple_id_masks_the_password() {
  _signed_project
  unset CICD_APPLE_API_KEY CICD_APPLE_API_KEY_ID CICD_APPLE_API_ISSUER_ID
  export CICD_APPLE_ID=release@example.com CICD_APPLE_APP_PASSWORD=abcd-efgh-ijkl-mnop
  run_cicd package
  assert_status 0
  assert_called "--apple-id release@example.com --password abcd-efgh-ijkl-mnop --team-id TEAM123456"
  assert_not_contains "$ERR" "abcd-efgh-ijkl-mnop"
  assert_contains "$ERR" "--password "
}

test_swift_developer_id_without_identity_fails() {
  _signed_project
  export NO_IDENTITY=1
  run_cicd package
  assert_status 3
  assert_contains "$ERR" "Developer ID Application"
  assert_called "security delete-keychain"
}

test_swift_info_hides_the_apple_secrets() {
  _signed_project
  run_cicd info
  assert_status 0
  assert_contains "$ERR" "CICD_APPLE_CERTIFICATE_P12=****"
  assert_contains "$ERR" "CICD_APPLE_API_KEY=****"
  assert_contains "$ERR" "CICD_APPLE_API_KEY_ID=ABC123DEFG"
  assert_not_contains "$ERR" "MIGTAgEAMBMGByqGSM49"
}

test_swift_outside_macos_fails_with_a_clear_message() {
  _xcode_project 1.4.0
  commit_all
  _mock_xcode
  mock uname 'echo Linux'
  local op
  for op in build test package; do
    run_cicd "$op"
    assert_status 3
    assert_contains "$ERR" "Xcode projects need macOS"
    assert_contains "$ERR" "image: native"
  done
  assert_not_called "xcodebuild"
}

test_swift_spm_without_a_toolchain_fails_with_a_clear_message() {
  echo '// swift-tools-version:6.0' > Package.swift
  commit_all
  mock uname 'echo Linux'
  run_cicd build
  assert_status 3
  assert_contains "$ERR" "Swift packages need a Swift toolchain"
  assert_contains "$ERR" "image: swift:6.2"
}

test_swift_version_works_outside_macos() {
  _xcode_project 1.4.0
  commit_all
  mock uname 'echo Linux'
  run_cicd version --field project
  assert_status 0
  assert_eq "$OUT" "1.4.0"
}
