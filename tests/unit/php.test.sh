# shellcheck shell=bash
# PHP: Composer repository on S3 (cicd publish s3 --composer-url).

_composer_library() {
  cat > composer.json <<'JSON'
{
  "name": "eagerminds/orders-client",
  "type": "library",
  "require": {"php": ">=8.1"},
  "require-dev": {"phpunit/phpunit": "^11"},
  "autoload": {"psr-4": {"Eagerminds\\Orders\\": "src/"}},
  "autoload-dev": {"psr-4": {"Eagerminds\\Orders\\Tests\\": "tests/"}},
  "config": {"sort-packages": true}
}
JSON
  mkdir -p src tests vendor/phpunit
  echo '<?php' > src/Client.php
  echo '<?php' > tests/ClientTest.php
  echo x > vendor/phpunit/x.php
  printf 'vendor/\n' > .gitignore
  commit_all
}

# _mock_aws_s3 [INDEX_JSON] : S3 with an existing packages.json (ETag "e1"), or
# none. MOCK_PUT_FAILURES put-object calls fail with PreconditionFailed first.
_mock_aws_s3() {
  if [[ -n "${1:-}" ]]; then printf '%s' "$1" > "$TEST_TMP/index.json"; fi
  echo "${MOCK_PUT_FAILURES:-0}" > "$TEST_TMP/put-failures"
  mock aws '
case "$1 $2" in
  "sts get-caller-identity") echo "arn:aws:sts::123456789012:assumed-role/ci/s" ;;
  "s3 cp") for a in "$@"; do [[ -f "$a" ]] && cp "$a" "$TEST_TMP/uploaded.zip"; done; exit 0 ;;
  "s3api get-object")
    if [[ -f "$TEST_TMP/index.json" ]]; then cp "$TEST_TMP/index.json" "${@: -1}"; echo "{\"ETag\":\"\\\"e1\\\"\"}"
    else echo "An error occurred (NoSuchKey) when calling the GetObject operation: The specified key does not exist." >&2; exit 254; fi ;;
  "s3api put-object")
    n="$(cat "$TEST_TMP/put-failures")"
    if (( n > 0 )); then echo $((n - 1)) > "$TEST_TMP/put-failures"
      echo "An error occurred (PreconditionFailed) when calling the PutObject operation" >&2; exit 254; fi
    while (($#)); do [[ "$1" == --body ]] && cp "$2" "$TEST_TMP/put.json"; shift; done ;;
esac'
}

test_publish_s3_composer_repository_adds_the_release() {
  _composer_library
  git tag -a v1.2.0 -m r
  github_env 4
  github_tag v1.2.0
  aws_env
  _mock_aws_s3 '{"packages":{"eagerminds/orders-client":{"1.1.0":{"name":"eagerminds/orders-client","version":"1.1.0"}}}}'
  run_cicd publish s3 --destination s3://eagerminds-packages/composer --composer-url https://packages.eagerminds.tech/composer/
  assert_status 0
  assert_called "aws s3 cp --only-show-errors"
  assert_called "s3://eagerminds-packages/composer/dist/eagerminds/orders-client/1.2.0.zip"
  assert_called "s3api put-object --bucket eagerminds-packages --key composer/packages.json"
  assert_called '--if-match "e1"'
  assert_eq "$(jq -r '.packages["eagerminds/orders-client"] | keys | join(",")' "$TEST_TMP/put.json")" "1.1.0,1.2.0"
  local entry='.packages["eagerminds/orders-client"]["1.2.0"]'
  assert_eq "$(jq -r "$entry.dist.url" "$TEST_TMP/put.json")" \
    "https://packages.eagerminds.tech/composer/dist/eagerminds/orders-client/1.2.0.zip"
  assert_eq "$(jq -r "$entry.dist.type + \" \" + $entry.dist.reference + \" \" + $entry.version" "$TEST_TMP/put.json")" "zip 1.2.0 1.2.0"
  assert_eq "$(jq -r "$entry | has(\"require-dev\"), has(\"autoload-dev\"), has(\"config\")" "$TEST_TMP/put.json" | sort -u)" "false"
  assert_eq "$(jq -r "$entry.dist.shasum" "$TEST_TMP/put.json")" "$(sha1sum "$TEST_TMP/uploaded.zip" | awk '{print $1}')"
  assert_eq "$(unzip -Z1 "$TEST_TMP/uploaded.zip" | sort | tr '\n' ' ')" ".gitignore composer.json src/ src/Client.php "
}

test_publish_s3_composer_first_development_build() {
  _composer_library
  github_env 5
  aws_env
  _mock_aws_s3
  run_cicd publish s3 --destination s3://eagerminds-packages --composer-url https://packages.eagerminds.tech
  assert_status 0
  assert_called "s3://eagerminds-packages/dist/eagerminds/orders-client/0.0.1-dev.5.zip"
  assert_called "--if-none-match *"
  assert_eq "$(jq -r '.packages["eagerminds/orders-client"] | keys[0]' "$TEST_TMP/put.json")" "0.0.1-dev"
  assert_eq "$(jq -r '.packages["eagerminds/orders-client"]["0.0.1-dev"].dist.reference' "$TEST_TMP/put.json")" "0.0.1-dev.5"
}

test_publish_s3_composer_retries_when_the_index_changes() {
  _composer_library
  github_env 5
  aws_env
  MOCK_PUT_FAILURES=1 _mock_aws_s3 '{"packages":{}}'
  run_cicd publish s3 --destination s3://eagerminds-packages --composer-url https://packages.eagerminds.tech
  assert_status 0
  assert_eq "$(grep -c "s3api put-object" "$MOCK_LOG")" "2"
  assert_contains "$ERR" "changed while it was being updated"
}

test_publish_s3_composer_needs_a_php_library() {
  echo 1.0.0 > VERSION
  commit_all
  github_env 5
  aws_env
  _mock_aws_s3
  run_cicd publish s3 --destination s3://eagerminds-packages --composer-url https://packages.eagerminds.tech
  assert_status 2
  assert_contains "$ERR" "--composer-url publishes PHP libraries"
}

test_composer_versions() {
  load_lib
  assert_eq "$(_composer_version 1.2.0)" "1.2.0"
  assert_eq "$(_composer_version 1.2.1-dev.57)" "1.2.1-dev"
  assert_eq "$(_composer_version 1.2.0-dev)" "1.2.0-dev"
  assert_eq "$(_composer_version 2.0.0-rc.1)" "2.0.0-RC1"
  assert_eq "$(_composer_version 2.0.0-beta2)" "2.0.0-beta2"
  assert_eq "$(_composer_version 1.0.0-SNAPSHOT)" "1.0.0-dev"
}
