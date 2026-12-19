# shellcheck shell=bash
# cicd test - run the test suite.

usage() {
  cat <<'EOF'
Usage: cicd test [options]

Runs the tests of the detected technology. Reports are written as JUnit XML
in the usual folder of each tool (surefire-reports, build/test-results,
test-results/); upload them as an artifact or publish them with a test
reporter action:
  maven   mvn verify                          gradle  gradle check
  node    <pm> run test:ci (or test), CI=true php     composer test, else vendor/bin/phpunit
  python  pytest (coverage), else unittest    make    make test (CICD_MAKE_TEST_TARGET)
  swift   xcodebuild test (.xcresult), or swift test
  dotnet  dotnet test (TRX -> JUnit, coverage opencover/cobertura)
  generic no-op (use --command)

Options:
  --args "ARGS"       Extra arguments for the test tool           [CICD_TEST_ARGS]
  --command "CMD"     Replace the default test command            [CICD_TEST_COMMAND]
  --tech NAME         Force technology                            [CICD_TECH]
  --project-dir DIR   Project directory (monorepos)               [CICD_PROJECT_DIR]
  --dry-run, --debug

Technology settings: CICD_NODE_TEST_SCRIPT, CICD_PHP_COVERAGE, CICD_DOTNET_PROJECT,
CICD_PYTHON_COVERAGE, CICD_SWIFT_COVERAGE, CICD_XCODE_TEST_PLAN, CICD_MAKE_TEST_TARGET.
EOF
}

op_main() {
  cli_init "args= command=" "$@"
  op_begin
  tech_op test
}
