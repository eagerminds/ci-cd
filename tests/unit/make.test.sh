# shellcheck shell=bash
# Make adapter, with a real make and small Makefiles.

_makefile() {
  printf '%s\n' "$@" | sed 's/^>/\t/' > Makefile
}

test_make_runs_build_and_test_targets() {
  _makefile '.PHONY: build test' 'build:' '>echo built > built.txt' 'test:' '>echo tested > tested.txt'
  run_cicd build
  assert_status 0
  assert_eq "$(cat built.txt)" "built"
  run_cicd test --args "-s"
  assert_status 0
  assert_eq "$(cat tested.txt)" "tested"
}

test_make_missing_target_warns() {
  _makefile 'build:' '>true'
  run_cicd test
  assert_status 0
  assert_contains "$ERR" "no 'test' target"
}

test_make_custom_targets() {
  _makefile '.PHONY: check' 'check:' '>echo checked > checked.txt'
  export CICD_MAKE_TEST_TARGET=check
  run_cicd test
  assert_status 0
  assert_file checked.txt
}

test_make_package_collects_artifacts_with_version() {
  _makefile '.PHONY: package' 'package:' '>mkdir -p dist && echo "$$CICD_ARTIFACT_VERSION" > dist/app-$$CICD_ARTIFACT_VERSION.txt'
  echo "2.1.0" > VERSION
  commit_all
  github_env 9
  run_cicd package
  assert_status 0
  local f
  f=.cicd/artifacts/app-2.1.1-dev.9.txt
  assert_contains "$(cat "$f")" "2.1.1-dev.9"
  assert_contains "$(cat .cicd/artifacts/MANIFEST)" "file"
}

test_make_package_without_target_falls_back_to_generic() {
  _makefile 'build:' '>true'
  echo "1.0.0" > VERSION
  echo "data" > data.txt
  commit_all
  run_cicd package
  assert_status 0
  ls .cicd/artifacts/*.zip >/dev/null || fail "zip expected"
}

test_make_package_without_files_fails() {
  _makefile '.PHONY: package' 'package:' '>true'
  echo "1.0.0" > VERSION
  commit_all
  run_cicd package
  assert_status 1
  assert_contains "$ERR" "CICD_MAKE_ARTIFACTS"
}
