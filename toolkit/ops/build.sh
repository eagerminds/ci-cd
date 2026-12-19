# shellcheck shell=bash
# cicd build - compile the project.

usage() {
  cat <<'EOF'
Usage: cicd build [options]

Compiles the project with the toolchain of the detected technology:
  maven   mvn test-compile -DskipTests        gradle  gradle classes testClasses
  node    <pm> install + run build            php     composer install + validate (+ build script)
  dotnet  dotnet restore + build -c Release   python  dependencies in .venv + compileall
  swift   xcodebuild build, or swift build    make    make build (CICD_MAKE_BUILD_TARGET)
  generic no-op (use --command)

Options:
  --args "ARGS"       Extra arguments for the build tool          [CICD_BUILD_ARGS]
  --command "CMD"     Replace the default build with a command    [CICD_BUILD_COMMAND]
  --tech NAME         Force technology (listed by 'cicd --help')  [CICD_TECH]
  --project-dir DIR   Project directory (monorepos)                [CICD_PROJECT_DIR]
  --dry-run, --debug

Private dependencies are resolved from CodeArtifact when CICD_CODEARTIFACT_DOMAIN
and CICD_CODEARTIFACT_REPOSITORY are defined (job needs 'permissions: id-token: write').
EOF
}

op_main() {
  cli_init "args= command=" "$@"
  op_begin
  tech_op build
}
