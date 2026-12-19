# shellcheck shell=bash
# The cicd action: resolution of the runner image from its inputs and version.

# _resolve IMAGE ACTION_REF : runs actions/cicd/resolve-image.sh (the step
# "Resolve the runner image") and prints the image it selects. PROJECT_DIR,
# INPUT_TOOLKIT_REF and GITHUB_WORKSPACE come from the caller.
_resolve() {
  : > "$TEST_TMP/output"
  INPUT_IMAGE="$1" ACTION_REF="$2" GITHUB_OUTPUT="$TEST_TMP/output" RUNNER_TEMP="$TEST_TMP" \
    bash "$REPO_ROOT/actions/cicd/resolve-image.sh" > "$TEST_TMP/resolve.log" || { cat "$TEST_TMP/resolve.log" >&2; return 1; }
  sed -n 's/^image=//p' "$TEST_TMP/output"
}

test_action_image_follows_the_major_version() {
  assert_eq "$(_resolve java:21 v1)" "ghcr.io/eagerminds/cicd-java:21-1"
  assert_eq "$(_resolve node:22-browsers v1.2)" "ghcr.io/eagerminds/cicd-node:22-browsers-1.2"
  assert_eq "$(_resolve base v1.2.3)" "ghcr.io/eagerminds/cicd-base:1.2.3"
}

test_action_image_from_a_development_tag() {
  assert_eq "$(_resolve java:25 v1.5.0-dev.12)" "ghcr.io/eagerminds/cicd-java:25-1.5.0-dev.12"
  assert_eq "$(_resolve base v1.5.0-dev.12)" "ghcr.io/eagerminds/cicd-base:1.5.0-dev.12"
}

test_action_image_from_a_branch_is_the_dev_channel() {
  assert_eq "$(_resolve php:8.5 main)" "ghcr.io/eagerminds/cicd-php:8.5-dev"
  assert_eq "$(_resolve base 3f2a9c1d00000000000000000000000000000000)" "ghcr.io/eagerminds/cicd-base:dev"
  assert_eq "$(_resolve base v1.5.0-rc.1)" "ghcr.io/eagerminds/cicd-base:dev" "only dev tags select their images"
}

test_action_full_image_reference() {
  assert_eq "$(_resolve registry.example.com/cicd-java:21-test v1)" "registry.example.com/cicd-java:21-test"
}

test_action_rejects_an_invalid_image() {
  if _resolve 'java:21; rm -rf /' v1 2>/dev/null; then fail "an invalid image was accepted"; fi
}

test_action_toolkit_ref_wins_over_the_action_ref() {
  assert_eq "$(INPUT_TOOLKIT_REF=refs/tags/v1.1.0-dev.5 _resolve java:25 main)" "ghcr.io/eagerminds/cicd-java:25-1.1.0-dev.5"
  assert_eq "$(INPUT_TOOLKIT_REF=v1 _resolve base 3f2a9c1)" "ghcr.io/eagerminds/cicd-base:1"
  assert_eq "$(INPUT_TOOLKIT_REF=refs/heads/main _resolve base v1)" "ghcr.io/eagerminds/cicd-base:dev"
  assert_eq "$(INPUT_TOOLKIT_REF=eagerminds/ci-cd/.github/workflows/project.yml@refs/tags/v1.1.0 _resolve php:8.5 v1)" "ghcr.io/eagerminds/cicd-php:8.5-1.1.0"
  assert_eq "$(INPUT_TOOLKIT_REF=eagerminds/ci-cd/.github/workflows/project.yml@refs/heads/main _resolve base v1)" "ghcr.io/eagerminds/cicd-base:dev"
}

# --- image auto: the toolchain of .tool-versions -------------------------------

_auto() { GITHUB_WORKSPACE="$PWD/ws" PROJECT_DIR="${1:-}" _resolve auto v1; }

test_action_auto_image_from_tool_versions() {
  mkdir -p ws/lib ws/web ws/api ws/php ws/py ws/net ws/pkg
  touch ws/lib/pom.xml ws/web/package.json ws/php/composer.json ws/py/pyproject.toml ws/net/App.csproj ws/pkg/Package.swift
  printf 'java temurin-25.0.1+8\n' > ws/lib/.tool-versions
  printf '# tools\nnodejs 26.13.1\n' > ws/web/.tool-versions
  printf 'php 8.5.1\n' > ws/php/.tool-versions
  printf 'python 3.13.2\n' > ws/py/.tool-versions
  printf 'dotnet 10.0.100\n' > ws/net/.tool-versions
  printf 'swift 6.4\n' > ws/pkg/.tool-versions
  assert_eq "$(_auto lib)" "ghcr.io/eagerminds/cicd-java:25-1"
  assert_eq "$(_auto web)" "ghcr.io/eagerminds/cicd-node:26-1"
  assert_eq "$(_auto php)" "ghcr.io/eagerminds/cicd-php:8.5-1"
  assert_eq "$(_auto py)" "ghcr.io/eagerminds/cicd-python:3.13-1"
  assert_eq "$(_auto net)" "ghcr.io/eagerminds/cicd-dotnet:10.0-1"
  assert_eq "$(_auto pkg)" "ghcr.io/eagerminds/cicd-swift:6.4-1"
  assert_contains "$(cat "$TEST_TMP/output")" "toolchain=swift:6.4"
}

test_action_auto_image_old_java_versions() {
  mkdir -p ws && touch ws/pom.xml
  printf 'java corretto-8.452.09.1\n' > ws/.tool-versions
  assert_eq "$(_auto)" "ghcr.io/eagerminds/cicd-java:8-1"
  printf 'java 21\n' > ws/.tool-versions
  assert_eq "$(_auto)" "ghcr.io/eagerminds/cicd-java:21-1"
}

test_action_auto_image_chooses_by_the_descriptor() {
  mkdir -p ws && touch ws/package.json
  printf 'java 25\nnodejs 24.1.0\n' > ws/.tool-versions
  assert_eq "$(_auto)" "ghcr.io/eagerminds/cicd-node:24-1"
}

test_action_auto_image_without_tool_versions() {
  mkdir -p ws/site ws/web
  touch ws/site/index.html ws/web/package.json
  assert_eq "$(_auto site)" "ghcr.io/eagerminds/cicd-base:1"
  if _auto web 2>/dev/null; then fail "a node project without .tool-versions was accepted"; fi
  assert_contains "$(cat "$TEST_TMP/resolve.log")" 'add a .tool-versions to web with the version of node (e.g. "nodejs 26")'
}

test_action_auto_image_needs_an_image_of_the_toolchain() {
  mkdir -p ws && touch ws/pom.xml
  printf 'java 23\n' > ws/.tool-versions
  if _auto 2>/dev/null; then fail "a toolchain without image was accepted"; fi
  assert_contains "$(cat "$TEST_TMP/resolve.log")" "No java image for '23'"
  assert_contains "$(cat "$TEST_TMP/resolve.log")" "available java toolchains: 8 11 17 21 25"
  printf 'nodejs 26\n' > ws/.tool-versions
  if _auto 2>/dev/null; then fail "a java project without java in .tool-versions was accepted"; fi
  assert_contains "$(cat "$TEST_TMP/resolve.log")" "has no version of java"
}

test_action_native_mode() {
  assert_eq "$(RUNNER_OS=macOS _resolve native v1)" "native"
  if RUNNER_OS=Windows _resolve native v1 2>/dev/null; then fail "native was accepted on Windows"; fi
}

# _run_step : runs the "cicd ${{ inputs.run }}" step of the action with a mocked
# docker; the docker command line is in the calls log.
_run_step() {
  local script="$TEST_TMP/step.sh"
  awk '
    /- name: cicd \$\{\{ inputs.run \}\}/ { step = 1 }
    step && /^      run: \|/ { body = 1; next }
    body && /^    - name:/ { exit }
    body { sub(/^        /, ""); print }
  ' "$REPO_ROOT/actions/cicd/action.yml" > "$script"
  mock docker
  CICD_IMAGE=ghcr.io/eagerminds/cicd-node:26-1 CICD_CACHE="$TEST_TMP/cache" CICD_RUN=build \
    INPUT_CACHE=false INPUT_DOCKER=false GITHUB_WORKSPACE="$TEST_TMP/project" RUNNER_TEMP="$TEST_TMP" \
    GITHUB_OUTPUT="$TEST_TMP/output" bash "$script"
}

test_action_forwards_the_job_token_and_the_extra_variables() {
  STATUS=0
  GITHUB_TOKEN=ghs_JOB CICD_FORWARD_ENV="PACT_TOKEN, OTHER" PACT_TOKEN=secret OTHER=1 NOT_FORWARDED=x \
    _run_step >/dev/null 2>&1 || STATUS=$?
  assert_status 0
  assert_called "-e GITHUB_TOKEN"
  assert_called "-e PACT_TOKEN"
  assert_called "-e OTHER"
  assert_not_called "NOT_FORWARDED"
  assert_not_called "ghs_JOB"
  assert_not_called "secret"
}

test_action_rejects_an_invalid_forwarded_name() {
  STATUS=0
  CICD_FORWARD_ENV='A;B' _run_step >/dev/null 2>&1 || STATUS=$?
  assert_status 2
  assert_not_called "docker run"
}
