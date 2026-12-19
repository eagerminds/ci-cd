# shellcheck shell=bash
# Python adapter: pyproject.toml versions, uv/Poetry/pip, pytest, packaging and
# CodeArtifact, with mocked tools.

_pyproject() {
  cat > pyproject.toml <<EOF
[build-system]
requires = ["hatchling"]
build-backend = "hatchling.build"

[project]
name = "demo-app"
version = "${1:-1.4.0}"   # the version
dependencies = ["requests>=2"]

[project.optional-dependencies]
dev = ["pytest", "pytest-cov"]
docs = ["mkdocs"]

[dependency-groups]
test = ["pytest-mock"]

[tool.other]
version = "9.9.9"
EOF
}

_mock_aws_ca() {
  mock aws '
case "$1 $2" in
  "sts get-caller-identity") echo "arn:aws:sts::123456789012:assumed-role/build/s" ;;
  "codeartifact get-authorization-token") echo "SECRET-CA-TOKEN-123" ;;
  "codeartifact get-repository-endpoint") echo "https://eagerminds-123456789012.d.codeartifact.eu-west-1.amazonaws.com/${10}/libs/" ;;
esac'
}

test_python_version_get_set() {
  _pyproject 1.4.0
  load_lib
  ctx_init
  assert_eq "$(tech_python_version_source)" "descriptor"
  assert_eq "$(tech_python_version_get)" "1.4.0"
  tech_python_version_set 1.5.0
  assert_eq "$(tech_python_version_get)" "1.5.0"
  assert_contains "$(cat pyproject.toml)" 'version = "9.9.9"' "other tables untouched"
  assert_contains "$(cat pyproject.toml)" 'name = "demo-app"'
}

test_python_pep440_prerelease_is_read_as_semver() {
  load_lib
  ctx_init
  local pep semver
  while read -r pep semver; do
    _pyproject "$pep"
    assert_eq "$(tech_python_version_get)" "$semver" "$pep"
  done <<'EOF'
2.0.0.dev0 2.0.0-dev.0
2.0.0.dev7+local 2.0.0-dev.7
2.0.0rc1 2.0.0-rc.1
2.0.0b2 2.0.0-beta.2
2.0.0a3 2.0.0-alpha.3
2.0.0 2.0.0
EOF
}

test_python_install_of_a_pep440_prerelease_with_cicd_version() {
  _pyproject 0.2.3.dev0
  commit_all
  mock python3
  mock pyproject-build 'mkdir -p dist; touch dist/demo_app-0.2.3.dev0-py3-none-any.whl'
  CICD_VERSION=0.2.3-dev.local run_cicd install --repository repo
  assert_status 0
  assert_file "$PWD/repo/python/demo_app-0.2.3.dev0-py3-none-any.whl"
  assert_contains "$(cat pyproject.toml)" 'version = "0.2.3.dev0"'
}

test_python_poetry_version_and_tags_fallback() {
  printf '[tool.poetry]\nname = "lib"\nversion = '"'"'2.0.0'"'"'\n' > pyproject.toml
  load_lib
  ctx_init
  assert_eq "$(tech_python_version_get)" "2.0.0"
  assert_eq "$(_py_tool)" "poetry"
  printf '[project]\nname = "lib"\ndynamic = ["version"]\n' > pyproject.toml
  assert_eq "$(tech_python_version_source)" "tag"
}

test_python_detection_order() {
  echo 'requests' > requirements.txt
  printf 'build:\n\ttrue\n' > Makefile
  run_cicd version --format json
  assert_eq "$(jq -r .tech <<< "$OUT")" "python" "python wins over the Makefile"
  rm requirements.txt
  run_cicd version --format json
  assert_eq "$(jq -r .tech <<< "$OUT")" "make"
}

test_python_pip_installs_requirements_extras_and_groups() {
  _pyproject
  echo 'requests' > requirements.txt
  echo 'black' > requirements-dev.txt
  mock python3
  run_cicd build
  assert_status 0
  assert_called "python3 -m venv .venv"
  assert_called "python3 -m pip install -r requirements.txt -r requirements-dev.txt -e .[dev] --group test"
  assert_called "python3 -m compileall -q"
}

test_python_uv_and_poetry_install() {
  _pyproject
  touch uv.lock
  mock python3
  mock uv
  run_cicd build
  assert_status 0
  assert_called "uv sync --frozen"
  rm -rf uv.lock .cicd
  touch poetry.lock
  mock poetry
  run_cicd build
  assert_status 0
  assert_called "poetry install --no-interaction"
}

test_python_pytest_with_coverage_and_unittest_fallback() {
  _pyproject
  mock python3
  run_cicd test
  assert_status 0
  assert_called "python3 -m pytest --junitxml=test-results/junit.xml --cov --cov-report=xml:coverage.xml"
  : > "$MOCK_LOG"
  rm -rf .cicd
  mock python3 '[[ "$*" == "-c import pytest" ]] && exit 1; exit 0'
  run_cicd test
  assert_status 0
  assert_called "python3 -m unittest discover -v"
  assert_not_called "-m pytest"
}

test_python_package_library_sets_pep440_dev_version() {
  _pyproject 1.4.0
  commit_all
  github_env 42
  mock python3
  mock pyproject-build 'mkdir -p dist; touch dist/demo_app-1.4.1.dev42-py3-none-any.whl dist/demo_app-1.4.1.dev42.tar.gz'
  run_cicd package
  assert_status 0
  assert_contains "$(cat pyproject.toml)" 'version = "1.4.1.dev42"'
  assert_file .cicd/artifacts/demo_app-1.4.1.dev42-py3-none-any.whl
  assert_file .cicd/artifacts/demo_app-1.4.1.dev42.tar.gz
  assert_contains "$(cat .cicd/artifacts/MANIFEST)" "python"
}

test_python_package_app_zip_with_dependencies() {
  echo 'requests==2.32.0' > requirements.txt
  echo 'def handler(event, context): return 1' > handler.py
  mkdir -p tests && echo 'x' > tests/test_x.py
  commit_all
  github_env 7
  # pip install --target DIR: simulate an installed dependency.
  mock python3 'a="$*"; if [[ "$a" == *"--target"* ]]; then t="${a##*--target }"; t="${t%% *}"; mkdir -p "$t/requests"; touch "$t/requests/__init__.py"; fi'
  run_cicd package
  assert_status 0
  assert_called "python3 -m pip install --no-compile --target"
  local zip listing
  zip="$(ls .cicd/artifacts/*.zip)"
  listing="$(unzip -l "$zip")"
  assert_contains "$listing" "handler.py"
  assert_contains "$listing" "requests/__init__.py"
  assert_not_contains "$listing" "tests/test_x.py"
}

test_python_publish_codeartifact_with_twine() {
  _pyproject
  commit_all
  github_env 42
  aws_env
  _mock_aws_ca
  mkdir -p .cicd/artifacts && touch .cicd/artifacts/demo_app-1.4.1.dev42-py3-none-any.whl
  mock twine 'echo "$TWINE_USERNAME:$TWINE_PASSWORD" > "$TEST_TMP/twine-auth"'
  export CICD_CODEARTIFACT_DOMAIN=eagerminds CICD_CODEARTIFACT_REPOSITORY=py-libs
  run_cicd publish codeartifact
  assert_status 0
  assert_called "twine upload --non-interactive --repository-url https://eagerminds-123456789012.d.codeartifact.eu-west-1.amazonaws.com/pypi/libs/ .cicd/artifacts/demo_app-1.4.1.dev42-py3-none-any.whl"
  assert_eq "$(cat "$TEST_TMP/twine-auth")" "aws:SECRET-CA-TOKEN-123"
  assert_not_called "SECRET-CA-TOKEN-123"
  assert_not_contains "$ERR" "SECRET-CA-TOKEN-123"
}

test_python_resolves_dependencies_from_codeartifact() {
  _pyproject
  commit_all
  github_env 42
  aws_env
  _mock_aws_ca
  mock python3 'if [[ "$*" == "-m pip install"* ]]; then echo "$PIP_INDEX_URL" > "$TEST_TMP/index"; fi'
  export CICD_CODEARTIFACT_DOMAIN=eagerminds CICD_CODEARTIFACT_REPOSITORY=py-libs
  run_cicd build
  assert_status 0
  assert_eq "$(cat "$TEST_TMP/index")" "https://aws:SECRET-CA-TOKEN-123@eagerminds-123456789012.d.codeartifact.eu-west-1.amazonaws.com/pypi/libs/simple/"
  assert_not_contains "$ERR" "SECRET-CA-TOKEN-123"
}
