# shellcheck shell=bash
# cicd sonar - static analysis and quality gate.

usage() {
  cat <<'EOF'
Usage: cicd sonar [options]

Runs the SonarQube/SonarCloud analysis with the scanner of each technology
(Maven plugin, Gradle plugin, SonarScanner for .NET, sonar-scanner CLI) and,
by default, fails the step when the quality gate fails.

Run it in the same step as 'cicd build' / 'cicd test' so compiled classes and
coverage reports are available, and use 'clone: depth: full' for accurate blame.

Required environment (secured workspace variables):
  SONAR_HOST_URL      Server URL (https://sonarcloud.io for SonarCloud)
  SONAR_TOKEN         Analysis token

Options:
  --project-key KEY        Project key (default: repository slug)      [CICD_SONAR_PROJECT_KEY]
  --project-name NAME      Project display name                        [CICD_SONAR_PROJECT_NAME]
  --organization ORG       SonarCloud organization                     [CICD_SONAR_ORGANIZATION]
  --wait-quality-gate      Wait for and enforce the quality gate (default: true) [CICD_SONAR_WAIT_QUALITY_GATE]
  --quality-gate-timeout S Seconds to wait for the quality gate (default: 300)   [CICD_SONAR_QUALITY_GATE_TIMEOUT]
  --property KEY=VALUE     Extra analysis property (repeatable)        [CICD_SONAR_PROPERTIES, space separated]
  --args "ARGS"            Extra arguments for the build tool          [CICD_SONAR_ARGS]
  --skip                   Skip the analysis (logged)                  [CICD_SONAR_SKIP]
  --tech, --project-dir, --dry-run, --debug
EOF
}

op_main() {
  cli_init "project-key= project-name= organization= wait-quality-gate quality-gate-timeout= property+ args= skip" "$@"
  op_begin

  if [[ "$(opt_bool skip CICD_SONAR_SKIP false)" == true ]]; then
    log_warn "Sonar analysis skipped (--skip / CICD_SONAR_SKIP)."
    report_set skipped true
    return 0
  fi

  require_value "SONAR_HOST_URL (secured workspace variable)" "${SONAR_HOST_URL:-}"
  require_value "SONAR_TOKEN (secured workspace variable)" "${SONAR_TOKEN:-}"
  validate_regex SONAR_HOST_URL "$SONAR_HOST_URL" '^https?://[^[:space:]]+$' 'an http(s) URL'
  mask "$SONAR_TOKEN"
  export SONAR_HOST_URL SONAR_TOKEN

  SONAR_PROJECT_KEY="$(opt project-key CICD_SONAR_PROJECT_KEY "$CTX_REPO_SLUG")"
  validate_regex "--project-key / CICD_SONAR_PROJECT_KEY" "$SONAR_PROJECT_KEY" '^[A-Za-z0-9_.:-]{1,255}$' 'letters, digits, -, _, . or :'
  SONAR_PROJECT_NAME="$(opt project-name CICD_SONAR_PROJECT_NAME)"
  SONAR_ORGANIZATION="$(opt organization CICD_SONAR_ORGANIZATION)"
  SONAR_WAIT_QG="$(opt_bool wait-quality-gate CICD_SONAR_WAIT_QUALITY_GATE true)"
  SONAR_QG_TIMEOUT="$(opt quality-gate-timeout CICD_SONAR_QUALITY_GATE_TIMEOUT 300)"
  validate_regex "--quality-gate-timeout" "$SONAR_QG_TIMEOUT" '^[0-9]+$' 'seconds'
  SONAR_EXTRA_PROPS="$(opt_list property CICD_SONAR_PROPERTIES)"
  local p
  while IFS= read -r p; do
    [[ -z "$p" ]] || [[ "$p" =~ ^sonar\.[A-Za-z0-9._-]+=.*$ ]] || die_usage "Invalid --property '${p}' (expected sonar.key=value)"
    [[ "$p" == sonar.token=* || "$p" == sonar.login=* ]] && die_usage "Do not pass the token as a property: use the SONAR_TOKEN variable."
  done <<< "$SONAR_EXTRA_PROPS"
  export SONAR_PROJECT_KEY SONAR_PROJECT_NAME SONAR_ORGANIZATION SONAR_WAIT_QG SONAR_QG_TIMEOUT SONAR_EXTRA_PROPS

  tech_prepare
  version_resolve
  [[ "${CICD_CLONE_DEPTH_WARN:-true}" == true && -f "$(git rev-parse --git-dir 2>/dev/null)/shallow" ]] \
    && log_warn "Shallow clone detected: use 'clone: depth: full' on this step for accurate SCM data."

  report_set project_key "$SONAR_PROJECT_KEY"
  report_set quality_gate_enforced "$SONAR_WAIT_QG"
  local -a extra=()
  mapfile -t extra < <(split_args "$(opt args CICD_SONAR_ARGS)")
  log_info "Technology: ${CICD_TECH_DETECTED} | project: ${SONAR_PROJECT_KEY} | version: ${CICD_PROJECT_VERSION}"
  tech_call sonar "${extra[@]}"
}
