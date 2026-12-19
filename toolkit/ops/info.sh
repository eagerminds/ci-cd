# shellcheck shell=bash
# cicd info - diagnostics: context, technology, versions and tools.

OP_REPORT=false

usage() {
  cat <<'EOF'
Usage: cicd info

Prints the execution context, detected technology, computed versions and the
versions of the tools available in the image. Useful as the first command
when troubleshooting a pipeline.
EOF
}

_tool_version() {
  local name="$1"
  shift
  has_cmd "$name" || return 0
  printf '  %-15s %s\n' "$name" "$("$@" 2>&1 | head -n1 | tr -d '\r')" >&2
}

op_main() {
  cli_init "" "$@"
  op_begin
  tech_detect
  log_section "Project"
  {
    printf '  %-15s %s\n' technology "$CICD_TECH_DETECTED"
    if (version_resolve >/dev/null 2>&1); then
      version_resolve
      printf '  %-15s %s\n' "project ver." "$CICD_PROJECT_VERSION"
      printf '  %-15s %s\n' "artifact ver." "$CICD_ARTIFACT_VERSION"
      printf '  %-15s %s\n' "release build" "$CICD_IS_RELEASE"
    else
      printf '  %-15s %s\n' version "unable to compute (run 'cicd version --debug')"
    fi
  } >&2
  log_section "Tools"
  _tool_version bash bash --version
  _tool_version git git --version
  _tool_version java java -version
  _tool_version mvn mvn -v
  _tool_version gradle gradle --version --quiet
  _tool_version node node --version
  _tool_version npm npm --version
  _tool_version yarn yarn --version
  _tool_version pnpm pnpm --version
  _tool_version php php --version
  _tool_version composer composer --version --no-ansi
  _tool_version dotnet dotnet --version
  _tool_version swift swift --version
  _tool_version xcodebuild xcodebuild -version
  _tool_version xcbeautify xcbeautify --version
  _tool_version python python3 --version
  _tool_version aws aws --version
  _tool_version kubectl kubectl version --client
  _tool_version helm helm version --short
  _tool_version docker docker --version
  _tool_version sonar-scanner sonar-scanner --version
  _tool_version jq jq --version
  log_section "Configuration (CICD_* variables)"
  local v
  while IFS= read -r v; do
    case "$v" in
      *TOKEN*|*SECRET*|*PASSWORD*|*_KEY|*P12|*PROFILES) printf '  %s=****\n' "$v" >&2 ;;
      *) printf '  %s=%s\n' "$v" "$(redact "${!v}")" >&2 ;;
    esac
  done < <(compgen -e | grep '^CICD_' | grep -vE '^CICD_(HOME|VERSION_TOOLKIT|OP|WORKDIR|STATE_DIR|ARTIFACTS_DIR|REPORTS_DIR|TECH_DETECTED)$' | sort)
}
