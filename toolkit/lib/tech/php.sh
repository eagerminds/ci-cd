# shellcheck shell=bash
# PHP adapter (composer.json).
# Version: "version" in composer.json if present, otherwise git tags (Composer
# convention). CodeArtifact has no Composer format: packages are published as
# generic packages (zip). Libraries can be published to a Composer repository
# on S3 ('cicd publish s3 --composer-url').
#   CICD_PHP_COVERAGE=true        generate clover coverage with PHPUnit (pcov)
#   CICD_PACKAGE_EXCLUDES         extra zip exclusions (space separated globs)

tech_php_detect() { [[ -f composer.json ]]; }
tech_php_dev_suffix() { echo ""; }

tech_php_version_source() {
  if jq -e '.version' composer.json >/dev/null 2>&1; then echo descriptor; else echo tag; fi
}

tech_php_version_get() { jq -r '.version // empty' composer.json; }

tech_php_version_set() {
  [[ "$(tech_php_version_source)" == descriptor ]] || return 0
  local tmp
  tmp="$(tmp_file)"
  jq --indent 4 --arg v "$1" '.version = $v' composer.json > "$tmp" && cat "$tmp" > composer.json
}

_composer() { require_cmd composer; run composer --no-interaction --no-progress "$@"; }

_php_has_script() { jq -e --arg s "$1" '.scripts[$s] != null' composer.json >/dev/null 2>&1; }

_php_install() {
  require_cmd jq
  install_once "composer-$(file_hash composer.json composer.lock)" _composer install --prefer-dist
}

tech_php_build() {
  _php_install
  _composer validate --no-check-publish --no-check-all
  if _php_has_script build; then _composer run-script build "$@"; fi
}

tech_php_test() {
  _php_install
  if _php_has_script test; then
    _composer run-script test "$@"
  elif [[ -x vendor/bin/phpunit ]]; then
    local -a cov=()
    mkdir -p test-results/phpunit
    if is_true "${CICD_PHP_COVERAGE:-false}"; then cov=(--coverage-clover coverage/clover.xml); fi
    run vendor/bin/phpunit --log-junit test-results/phpunit/junit.xml "${cov[@]}" "$@"
  else
    die_pre "No 'test' composer script and no vendor/bin/phpunit found."
  fi
}

tech_php_package() {
  _composer install --prefer-dist --no-dev --optimize-autoloader "$@"
  local out="$CICD_ARTIFACTS_DIR/${CTX_REPO_SLUG}-${CICD_ARTIFACT_VERSION}.zip"
  local -a ex=('tests/*' 'test-results/*' 'coverage/*' 'node_modules/*' '.idea/*' '.vscode/*')
  local e
  while IFS= read -r e; do [[ -n "$e" ]] && ex+=("$e"); done < <(split_args "${CICD_PACKAGE_EXCLUDES:-}")
  zip_dir . "$out" "${ex[@]}"
  artifacts_add zip "$out"
}

tech_php_sonar() {
  local -a extra=()
  [[ -f coverage/clover.xml ]] && extra+=("sonar.php.coverage.reportPaths=coverage/clover.xml")
  [[ -f test-results/phpunit/junit.xml ]] && extra+=("sonar.php.tests.reportPath=test-results/phpunit/junit.xml")
  sonar_cli_scan "${extra[@]}"
}

tech_php_publish_codeartifact() {
  local repo="$1" f
  f="$(find "$CICD_ARTIFACTS_DIR" -maxdepth 1 -name '*.zip' 2>/dev/null | head -n1)"
  [[ -n "$f" ]] || die_pre "No zip artifact found in ${CICD_ARTIFACTS_DIR}. Run 'cicd package' first."
  ca_token
  ca_publish_generic "$f" "$CTX_REPO_SLUG" "$CICD_ARTIFACT_VERSION" "$repo"
  report_set published_version "$CICD_ARTIFACT_VERSION"
}

# --- Composer repository on S3 -------------------------------------------------
# A static Composer repository: packages.json with every version of every
# library, and their dist archives in dist/<vendor>/<package>/<version>.zip.
# Projects use it with {"type": "composer", "url": "<URL>"}, the URL that serves
# the bucket (CloudFront or the website endpoint of S3).

# _composer_version VERSION : the version in Composer's notation. Development
# builds share X.Y.Z-dev (the newest build wins; its dist reference changes);
# pre-releases become X.Y.Z-alphaN, -betaN or -RCN.
_composer_version() {
  local core suffix
  core="$(ver_core "$1")"
  suffix="$(ver_suffix "$1")"
  if [[ -z "$suffix" ]]; then
    printf '%s' "$core"
  elif [[ "${suffix,,}" =~ ^(alpha|beta|rc)[.-]?([0-9]*)$ ]]; then
    local label="${BASH_REMATCH[1]}"
    [[ "$label" == rc ]] && label=RC
    printf '%s-%s%s' "$core" "$label" "${BASH_REMATCH[2]}"
  else
    printf '%s-dev' "$core"
  fi
}

# _php_dist_zip OUT : dist archive of a library: its sources, without vendor/
# and without what a library does not ship (tests, CI state, editors).
_php_dist_zip() {
  local -a ex=('vendor/*' 'tests/*' 'test-results/*' 'coverage/*' 'node_modules/*' '.idea/*' '.vscode/*' '.github/*')
  local e
  while IFS= read -r e; do [[ -n "$e" ]] && ex+=("$e"); done < <(split_args "${CICD_PACKAGE_EXCLUDES:-}")
  zip_dir . "$1" "${ex[@]}"
}

# tech_php_publish_composer DESTINATION URL : publishes the library to the
# Composer repository stored in DESTINATION (s3://bucket[/prefix]) and served
# at URL.
tech_php_publish_composer() {
  local dest="${1%/}" url="${2%/}" name version cversion key zip sha entry
  name="$(jq -r '.name // empty' composer.json)"
  validate_regex "name in composer.json" "$name" '^[a-z0-9]([_.-]?[a-z0-9]+)*/[a-z0-9](([_.]|-{1,2})?[a-z0-9]+)*$' 'vendor/package'
  version="$CICD_ARTIFACT_VERSION"
  cversion="$(_composer_version "$version")"
  key="dist/${name}/${version}.zip"
  zip="$(tmp_dir)/${version}.zip"
  _php_dist_zip "$zip"
  sha="$( (sha1sum "$zip" 2>/dev/null || shasum -a 1 "$zip") | awk '{print $1}')"
  entry="$(tmp_file)"
  jq --arg v "$cversion" --arg url "${url}/${key}" --arg ref "$version" --arg sha "$sha" \
    --arg time "$(date -u +%Y-%m-%dT%H:%M:%S+00:00)" \
    'del(.config, ."require-dev", ."autoload-dev", .scripts, ."scripts-descriptions", .repositories, ."minimum-stability", ."prefer-stable")
     | .version = $v | .time = $time | .dist = {type: "zip", url: $url, reference: $ref, shasum: $sha}' composer.json > "$entry"
  log_info "Composer repository ${url}: ${name} ${cversion} (dist ${key})"
  report_set package "${name}@${cversion}"
  report_set published_version "$cversion"
  aws_auth
  run_mut aws s3 cp --only-show-errors "$zip" "${dest}/${key}" \
    --metadata "commit=${CTX_COMMIT},build=${CTX_BUILD_NUMBER},version=${version}"
  if is_dry_run; then
    log_warn "Dry-run: ${dest}/packages.json was not updated."
    return 0
  fi
  _composer_index_add "${dest}/packages.json" "$name" "$cversion" "$entry"
  log_success "Published ${name} ${cversion} to ${url}"
}

# _composer_index_add S3_URI NAME VERSION ENTRY_FILE : adds (or replaces) the
# version in packages.json. Optimistic concurrency with the conditional writes
# of S3: the write only succeeds if nobody changed the index since it was read;
# otherwise it is read and merged again.
_composer_index_add() {
  local uri="$1" name="$2" version="$3" entry="$4" bucket key attempt etag cur meta next err
  bucket="${uri#s3://}"
  key="${bucket#*/}"
  bucket="${bucket%%/*}"
  cur="$(tmp_file)" meta="$(tmp_file)" next="$(tmp_file)" err="$(tmp_file)"
  for attempt in 1 2 3 4 5; do
    etag=""
    if aws s3api get-object --bucket "$bucket" --key "$key" "$cur" > "$meta" 2> "$err"; then
      etag="$(jq -r '.ETag // empty' "$meta")"
      jq -e 'type == "object" and has("packages")' "$cur" >/dev/null 2>&1 \
        || die "${uri} is not the index of a Composer repository (packages.json)."
    elif grep -qE 'NoSuchKey|Not Found|\(404\)' "$err"; then
      log_info "First library of the repository: creating ${uri}"
      echo '{"packages":{}}' > "$cur"
    else
      die "Cannot read ${uri}: $(tr '\n' ' ' < "$err")"
    fi
    jq --arg n "$name" --arg v "$version" --slurpfile e "$entry" \
      '.packages |= (if type == "object" then . else {} end) | .packages[$n][$v] = $e[0]' "$cur" > "$next"
    local -a cond=(--if-none-match '*')
    [[ -n "$etag" ]] && cond=(--if-match "$etag")
    log_cmd aws s3api put-object --bucket "$bucket" --key "$key" "${cond[@]}"
    if aws s3api put-object --bucket "$bucket" --key "$key" --body "$next" --content-type application/json \
        --cache-control no-cache "${cond[@]}" > /dev/null 2> "$err"; then
      return 0
    fi
    grep -qE 'PreconditionFailed|ConditionalRequestConflict|\(412\)|\(409\)' "$err" \
      || die "Cannot write ${uri}: $(tr '\n' ' ' < "$err")"
    log_warn "${uri} changed while it was being updated: reading it again (attempt ${attempt})"
    sleep "$attempt"
  done
  die "Could not update ${uri}: it kept changing."
}

# tech_php_install : the dist zip of the library, with its version in
# composer.json, in INSTALL_REPOSITORY/composer: a Composer repository of type
# artifact.
tech_php_install() {
  local name version dest zip stage
  name="$(jq -r '.name // empty' composer.json)"
  validate_regex "name in composer.json" "$name" '^[a-z0-9]([_.-]?[a-z0-9]+)*/[a-z0-9](([_.]|-{1,2})?[a-z0-9]+)*$' 'vendor/package'
  version="$(_composer_version "$CICD_ARTIFACT_VERSION")"
  dest="$INSTALL_REPOSITORY/composer"
  zip="${dest}/${name//\//-}-${CICD_ARTIFACT_VERSION}.zip"
  _php_dist_zip "$zip"
  stage="$(tmp_dir)"
  jq --arg v "$version" '.version = $v' composer.json > "$stage/composer.json"
  (cd "$stage" && run zip -q "$zip" composer.json)
  _install_done "$zip" \
    "composer.json: \"repositories\": [{\"type\": \"artifact\", \"url\": \"${dest}\"}]" \
    "composer require ${name}:${version}"
}
