# shellcheck shell=bash
# cicd version - print the computed versions (machine-readable on stdout).

OP_REPORT=false
OP_BANNER=false

usage() {
  cat <<'EOF'
Usage: cicd version [--format plain|env|json] [--field artifact|project|release]

Prints the version computed by the toolkit:
  project    version declared by the project (descriptor or latest release tag)
  artifact   version used for images/packages: the release version in tag
             pipelines, otherwise <next>-dev.<build> (e.g. 1.4.1-dev.57), where
             <next> is the release the build prepares
  release    "true" when the pipeline was triggered by a release tag

Examples:
  cicd version                          # 1.4.1-dev.57
  cicd version --field project          # 1.4.1-SNAPSHOT
  source <(cicd version --format env)   # exports CICD_* variables

Options:
  --format FORMAT   plain (default), env or json
  --field FIELD     Value printed in plain format (default: artifact)
  --tech, --project-dir, --debug
EOF
}

op_main() {
  cli_init "format= field=" "$@"
  op_begin
  local format field
  format="$(opt format "" plain)"
  field="$(opt field "" artifact)"
  validate_enum "--format" "$format" "plain|env|json"
  validate_enum "--field" "$field" "artifact|project|release"

  tech_detect
  version_resolve
  case "$format" in
    plain)
      case "$field" in
        artifact) echo "$CICD_ARTIFACT_VERSION" ;;
        project) echo "$CICD_PROJECT_VERSION" ;;
        release) echo "$CICD_IS_RELEASE" ;;
      esac ;;
    env)
      printf 'export CICD_TECH=%q\n' "$CICD_TECH_DETECTED"
      printf 'export CICD_PROJECT_VERSION=%q\n' "$CICD_PROJECT_VERSION"
      printf 'export CICD_ARTIFACT_VERSION=%q\n' "$CICD_ARTIFACT_VERSION"
      printf 'export CICD_IS_RELEASE=%q\n' "$CICD_IS_RELEASE" ;;
    json)
      printf '{"tech":"%s","project_version":"%s","artifact_version":"%s","is_release":%s}\n' \
        "$CICD_TECH_DETECTED" "$(json_escape "$CICD_PROJECT_VERSION")" "$(json_escape "$CICD_ARTIFACT_VERSION")" "$CICD_IS_RELEASE" ;;
  esac
}
