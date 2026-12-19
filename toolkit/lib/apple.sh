# shellcheck shell=bash
# -----------------------------------------------------------------------------
# apple.sh - code signing and notarization of macOS apps distributed outside
# the Mac App Store (Developer ID). Used by the swift adapter.
#
# Secrets (secrets of the GitHub environment of the job that packages):
#   CICD_APPLE_CERTIFICATE_P12        base64 of a .p12 with the "Developer ID
#                                     Application" certificate and its private key
#   CICD_APPLE_CERTIFICATE_PASSWORD   password of the .p12
#   CICD_APPLE_PROVISIONING_PROFILES  base64 of the provisioning profiles the
#                                     targets need, comma-separated (only apps
#                                     with capabilities that require a profile)
#   CICD_APPLE_API_KEY                App Store Connect API key: contents of the
#                                     .p8 (PEM) or its base64
#   CICD_APPLE_API_KEY_ID, CICD_APPLE_API_ISSUER_ID   id and issuer of the key
#   Instead of the API key (notarization only): CICD_APPLE_ID and
#   CICD_APPLE_APP_PASSWORD (app-specific password of that Apple Account).
#   CICD_APPLE_TEAM_ID                team (default: the one of the certificate)
#
# The certificate lives in a temporary keychain with a random password, first
# in the search list while the operation runs; at exit the keychain, the key
# and the profiles are removed and the search list restored (self-hosted
# runners keep nothing).
# -----------------------------------------------------------------------------

[[ -n "${_CICD_APPLE_LOADED:-}" ]] && return 0
_CICD_APPLE_LOADED=1

_APPLE_SIGNING_READY=""
_APPLE_KEYCHAIN=""
_APPLE_KEYCHAINS_BEFORE=()
_APPLE_IDENTITY=""        # SHA-1 of the Developer ID Application identity
_APPLE_TEAM=""
_APPLE_PROFILES=()        # installed profile files (removed at exit)
_APPLE_PROFILE_MAP=()     # bundle-id=uuid
_APPLE_API_KEY_FILE=""
_APPLE_NOTARY=()          # notarytool authentication arguments

# _apple_b64d : base64 from stdin (whitespace ignored) to stdout.
_apple_b64d() { tr -d ' \t\r\n' | base64 --decode 2>/dev/null; }

# _apple_private_dir : private directory inside the temporary directory of the
# run (removed at exit with it).
_apple_private_dir() {
  local d
  d="$(mktemp -d "${_CICD_TMP_ROOT:-${TMPDIR:-/tmp}}/cicd-apple.XXXXXX")"
  chmod 700 "$d"
  _CICD_TMP_FILES+=("$d")
  printf '%s' "$d"
}

# _plist_string FILE KEY : first <string> value after <key>KEY</key> (XML plist).
_plist_string() {
  awk -v k="<key>$2</key>" '
    function value(s) { if (match(s, /<string>[^<]*<\/string>/)) { print substr(s, RSTART + 8, RLENGTH - 17); exit } }
    found { value($0) }
    !found && index($0, k) { found = 1; value(substr($0, index($0, k) + length(k))) }
  ' "$1"
}

apple_has_certificate() { [[ -n "${CICD_APPLE_CERTIFICATE_P12:-}" ]]; }
apple_has_api_key() { [[ -n "${CICD_APPLE_API_KEY:-}" ]]; }

# apple_signing_setup : temporary keychain with the certificate, provisioning
# profiles and team. Without CICD_APPLE_CERTIFICATE_P12 it uses the identities
# already installed on the runner (self-hosted Macs).
apple_signing_setup() {
  [[ -n "$_APPLE_SIGNING_READY" ]] && return 0
  _APPLE_SIGNING_READY=1
  require_cmd security
  local -a search=()
  if apple_has_certificate; then
    local dir pw p12
    mask "$CICD_APPLE_CERTIFICATE_P12" "${CICD_APPLE_CERTIFICATE_PASSWORD:-}"
    dir="$(_apple_private_dir)"
    pw="$(od -An -tx1 -N24 /dev/urandom | tr -d ' \n')"
    mask "$pw"
    p12="$dir/certificate.p12"
    if ! printf '%s' "$CICD_APPLE_CERTIFICATE_P12" | _apple_b64d > "$p12" || [[ ! -s "$p12" ]]; then
      die_usage "CICD_APPLE_CERTIFICATE_P12 is not valid base64 (base64 -i certificate.p12)."
    fi
    _APPLE_KEYCHAIN="$dir/cicd-signing.keychain-db"
    mapfile -t _APPLE_KEYCHAINS_BEFORE < <(security list-keychains -d user | sed -E 's/^[[:space:]]*"?//; s/"?[[:space:]]*$//')
    at_exit apple_signing_cleanup
    log_info "Temporary keychain for code signing"
    run security create-keychain -p "$pw" "$_APPLE_KEYCHAIN"
    run security set-keychain-settings -lut 21600 "$_APPLE_KEYCHAIN"
    run security unlock-keychain -p "$pw" "$_APPLE_KEYCHAIN"
    run security import "$p12" -k "$_APPLE_KEYCHAIN" -f pkcs12 -P "${CICD_APPLE_CERTIFICATE_PASSWORD:-}" \
      -T /usr/bin/codesign -T /usr/bin/security -T /usr/bin/productbuild >/dev/null \
      || die_usage "Cannot import CICD_APPLE_CERTIFICATE_P12 (wrong CICD_APPLE_CERTIFICATE_PASSWORD?)."
    rm -f "$p12"
    run security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$pw" "$_APPLE_KEYCHAIN" >/dev/null
    run security list-keychains -d user -s "$_APPLE_KEYCHAIN" "${_APPLE_KEYCHAINS_BEFORE[@]}"
    search=("$_APPLE_KEYCHAIN")
  fi
  local line
  line="$(security find-identity -v -p codesigning "${search[@]}" | grep '"Developer ID Application: ' | head -n1 || true)"
  if [[ -n "$line" ]]; then
    _APPLE_IDENTITY="$(awk '{print $2}' <<< "$line")"
    log_info "Signing identity: $(sed -E 's/^[^"]*"([^"]*)".*$/\1/' <<< "$line")"
  fi
  _APPLE_TEAM="${CICD_APPLE_TEAM_ID:-$(sed -nE 's/^.*\(([A-Z0-9]{10})\)".*$/\1/p' <<< "$line")}"
  _apple_install_profiles
}

apple_signing_cleanup() {
  if [[ -n "$_APPLE_KEYCHAIN" ]]; then
    if ((${#_APPLE_KEYCHAINS_BEFORE[@]})); then
      security list-keychains -d user -s "${_APPLE_KEYCHAINS_BEFORE[@]}" >/dev/null 2>&1 || true
    fi
    security delete-keychain "$_APPLE_KEYCHAIN" >/dev/null 2>&1 || true
    _APPLE_KEYCHAIN=""
  fi
  ((${#_APPLE_PROFILES[@]})) && rm -f "${_APPLE_PROFILES[@]}"
  _APPLE_PROFILES=()
  return 0
}

# _apple_install_profiles : CICD_APPLE_PROVISIONING_PROFILES where Xcode looks
# for them (Xcode 16+ and earlier), named by UUID.
_apple_install_profiles() {
  [[ -n "${CICD_APPLE_PROVISIONING_PROFILES:-}" ]] || return 0
  local -a blobs=()
  local blob dir f plist uuid name appid target
  local -a targets=("$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles" "$HOME/Library/MobileDevice/Provisioning Profiles")
  mask "$CICD_APPLE_PROVISIONING_PROFILES"
  dir="$(_apple_private_dir)"
  IFS=',' read -ra blobs <<< "$(tr -d ' \t\r\n' <<< "$CICD_APPLE_PROVISIONING_PROFILES")"
  [[ -n "$_APPLE_KEYCHAIN" ]] || at_exit apple_signing_cleanup
  for blob in "${blobs[@]}"; do
    [[ -n "$blob" ]] || continue
    f="$dir/profile-${#_APPLE_PROFILE_MAP[@]}.provisionprofile"
    plist="$f.plist"
    if ! printf '%s' "$blob" | _apple_b64d > "$f" || [[ ! -s "$f" ]]; then
      die_usage "CICD_APPLE_PROVISIONING_PROFILES: invalid base64 (base64 -i profile.provisionprofile)."
    fi
    security cms -D -i "$f" > "$plist" 2>/dev/null || die_usage "CICD_APPLE_PROVISIONING_PROFILES: not a provisioning profile."
    uuid="$(_plist_string "$plist" UUID)"
    name="$(_plist_string "$plist" Name)"
    appid="$(_plist_string "$plist" com.apple.application-identifier)"
    [[ -n "$uuid" && -n "$appid" ]] || die_usage "CICD_APPLE_PROVISIONING_PROFILES: profile without UUID or application identifier."
    for target in "${targets[@]}"; do
      mkdir -p "$target"
      cp "$f" "$target/${uuid}.provisionprofile"
      _APPLE_PROFILES+=("$target/${uuid}.provisionprofile")
    done
    _APPLE_PROFILE_MAP+=("${appid#*.}=${uuid}")
    log_info "Provisioning profile '${name}' for ${appid#*.}"
  done
}

# apple_api_key_setup : the App Store Connect API key in a private file.
apple_api_key_setup() {
  [[ -n "$_APPLE_API_KEY_FILE" ]] && return 0
  apple_has_api_key || return 0
  [[ -n "${CICD_APPLE_API_KEY_ID:-}" && -n "${CICD_APPLE_API_ISSUER_ID:-}" ]] \
    || die_usage "CICD_APPLE_API_KEY needs CICD_APPLE_API_KEY_ID and CICD_APPLE_API_ISSUER_ID."
  mask "$CICD_APPLE_API_KEY"
  _APPLE_API_KEY_FILE="$(_apple_private_dir)/AuthKey_${CICD_APPLE_API_KEY_ID}.p8"
  if [[ "$CICD_APPLE_API_KEY" == *"BEGIN PRIVATE KEY"* ]]; then
    printf '%s\n' "$CICD_APPLE_API_KEY" > "$_APPLE_API_KEY_FILE"
  else
    printf '%s' "$CICD_APPLE_API_KEY" | _apple_b64d > "$_APPLE_API_KEY_FILE" \
      || die_usage "CICD_APPLE_API_KEY is neither a .p8 (PEM) nor its base64."
  fi
  chmod 600 "$_APPLE_API_KEY_FILE"
}

# apple_xcode_auth_args : xcodebuild arguments for automatic signing with the
# API key (profiles and cloud-managed certificates), one per line.
apple_xcode_auth_args() {
  [[ -n "$_APPLE_API_KEY_FILE" ]] || return 0
  printf '%s\n' -allowProvisioningUpdates -authenticationKeyPath "$_APPLE_API_KEY_FILE" \
    -authenticationKeyID "$CICD_APPLE_API_KEY_ID" -authenticationKeyIssuerID "$CICD_APPLE_API_ISSUER_ID"
}

# apple_notary_setup : notarytool credentials; returns 1 when there are none.
apple_notary_setup() {
  ((${#_APPLE_NOTARY[@]})) && return 0
  if apple_has_api_key; then
    apple_api_key_setup
    _APPLE_NOTARY=(--key "$_APPLE_API_KEY_FILE" --key-id "$CICD_APPLE_API_KEY_ID" --issuer "$CICD_APPLE_API_ISSUER_ID")
  elif [[ -n "${CICD_APPLE_ID:-}" ]]; then
    [[ -n "${CICD_APPLE_APP_PASSWORD:-}" ]] || die_usage "CICD_APPLE_ID needs CICD_APPLE_APP_PASSWORD (app-specific password)."
    [[ -n "${_APPLE_TEAM:-${CICD_APPLE_TEAM_ID:-}}" ]] || die_usage "CICD_APPLE_ID needs CICD_APPLE_TEAM_ID."
    mask "$CICD_APPLE_APP_PASSWORD"
    _APPLE_NOTARY=(--apple-id "$CICD_APPLE_ID" --password "$CICD_APPLE_APP_PASSWORD" --team-id "${_APPLE_TEAM:-$CICD_APPLE_TEAM_ID}")
  else
    return 1
  fi
}

# apple_notarize FILE : submit FILE (zip, dmg or pkg) to the Apple notary
# service and wait for the verdict; prints the log of a rejected submission.
apple_notarize() {
  local file="$1" out status id rc=0
  require_cmd xcrun
  out="$(tmp_file .json)"
  log_info "Notarizing $(basename "$file") (usually a few minutes)"
  run xcrun notarytool submit "$file" "${_APPLE_NOTARY[@]}" --wait \
    --timeout "${CICD_APPLE_NOTARY_TIMEOUT:-30m}" --output-format json > "$out" || rc=$?
  status="$(jq -r '.status // empty' "$out" 2>/dev/null || true)"
  id="$(jq -r '.id // empty' "$out" 2>/dev/null || true)"
  if [[ "$status" != Accepted ]]; then
    log_error "Notarization of $(basename "$file"): ${status:-failed (exit ${rc})}${id:+, submission ${id}}"
    if [[ -n "$id" ]]; then
      xcrun notarytool log "$id" "${_APPLE_NOTARY[@]}" >&2 || true
    fi
    die "Apple did not notarize $(basename "$file"): see the log above (hardened runtime, secure timestamp and Developer ID signature of every binary)."
  fi
  log_success "Notarized: $(basename "$file") (submission ${id})"
  report_set "notarization.$(basename "$file")" "$id"
}

apple_staple() { run xcrun stapler staple "$1" >&2; }

# apple_codesign FILE : Developer ID signature with secure timestamp (disk images).
apple_codesign() {
  [[ -n "$_APPLE_IDENTITY" ]] || die_pre "No 'Developer ID Application' identity to sign $(basename "$1")."
  local -a kc=()
  [[ -n "$_APPLE_KEYCHAIN" ]] && kc=(--keychain "$_APPLE_KEYCHAIN")
  run codesign --force --timestamp --sign "$_APPLE_IDENTITY" "${kc[@]}" "$1"
}

# apple_dmg APP OUTPUT_DMG [VOLUME_NAME] : compressed disk image with the app and
# a link to /Applications.
apple_dmg() {
  local app="$1" out="$2" volname="${3:-}" stage
  require_cmd hdiutil
  stage="$(tmp_dir)"
  [[ -n "$volname" ]] || volname="$(basename "$app" .app)"
  if has_cmd ditto; then run ditto "$app" "$stage/$(basename "$app")"; else cp -R "$app" "$stage/"; fi
  ln -s /Applications "$stage/Applications"
  mkdir -p "$(dirname "$out")"
  rm -f "$out"
  run hdiutil create -quiet -volname "$volname" -srcfolder "$stage" -ov -format UDZO "$out"
}

# apple_gatekeeper_check APP : Gatekeeper assessment (informative).
apple_gatekeeper_check() {
  has_cmd spctl || return 0
  local out
  if out="$(spctl --assess --type execute -vv "$1" 2>&1)"; then
    log_info "Gatekeeper: $(tr '\n' ' ' <<< "$out")"
  else
    log_warn "Gatekeeper rejects $(basename "$1"): $(tr '\n' ' ' <<< "$out")"
  fi
}
