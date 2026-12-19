# shellcheck shell=bash
# -----------------------------------------------------------------------------
# sonar.sh - shared SonarQube/SonarCloud settings.
#
# Scanners read SONAR_HOST_URL and SONAR_TOKEN from the environment (define
# them as secured workspace variables). Branch and pull request parameters are
# auto-detected by the scanners on GitHub Actions.
# -----------------------------------------------------------------------------

[[ -n "${_CICD_SONAR_LOADED:-}" ]] && return 0
_CICD_SONAR_LOADED=1

# sonar_props : prints common analysis properties, one KEY=VALUE per line.
# Uses SONAR_* variables prepared by ops/sonar.sh.
sonar_props() {
  echo "sonar.projectKey=${SONAR_PROJECT_KEY}"
  [[ -n "${SONAR_PROJECT_NAME:-}" ]] && echo "sonar.projectName=${SONAR_PROJECT_NAME}"
  [[ -n "${SONAR_ORGANIZATION:-}" ]] && echo "sonar.organization=${SONAR_ORGANIZATION}"
  echo "sonar.projectVersion=${CICD_PROJECT_VERSION}"
  echo "sonar.scm.revision=${CTX_COMMIT}"
  if [[ "${SONAR_WAIT_QG}" == true ]]; then
    echo "sonar.qualitygate.wait=true"
    echo "sonar.qualitygate.timeout=${SONAR_QG_TIMEOUT}"
  fi
  local p
  while IFS= read -r p; do
    [[ -n "$p" ]] && echo "$p"
  done <<< "${SONAR_EXTRA_PROPS:-}"
  return 0
}

# sonar_cli_scan [KEY=VALUE...] : run sonar-scanner CLI (Node, PHP, generic).
sonar_cli_scan() {
  require_cmd sonar-scanner
  local -a args=()
  local p
  while IFS= read -r p; do args+=("-D$p"); done < <(sonar_props)
  if [[ ! -f sonar-project.properties ]]; then
    args+=("-Dsonar.sources=${CICD_SONAR_SOURCES:-.}")
    args+=("-Dsonar.exclusions=${CICD_SONAR_EXCLUSIONS:-**/node_modules/**,**/vendor/**,**/dist/**,**/build/**,**/coverage/**,.cicd/**,**/*.min.js}")
  fi
  for p in "$@"; do args+=("-D$p"); done
  run sonar-scanner "${args[@]}"
}
