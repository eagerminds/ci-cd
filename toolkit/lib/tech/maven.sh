# shellcheck shell=bash
# Maven adapter (pom.xml). Uses ./mvnw when present.
#   CICD_MAVEN_SETTINGS                 custom settings.xml (optional)
#   CICD_SONAR_MAVEN_PLUGIN_VERSION     pin sonar-maven-plugin (optional)

tech_maven_detect() { [[ -f pom.xml ]]; }
tech_maven_version_source() { echo descriptor; }
tech_maven_dev_suffix() { echo "-SNAPSHOT"; }

_maven_init() {
  [[ -n "${_MAVEN_READY:-}" ]] && return 0
  _MAVEN_BIN=mvn
  if [[ -x ./mvnw ]]; then _MAVEN_BIN=./mvnw; else require_cmd mvn; fi
  _MAVEN_ARGS=(-B -ntp)
  if [[ -n "${CICD_MAVEN_SETTINGS:-}" ]]; then
    validate_file CICD_MAVEN_SETTINGS "$CICD_MAVEN_SETTINGS"
    _MAVEN_ARGS+=(-s "$CICD_MAVEN_SETTINGS")
  fi
  _MAVEN_READY=1
}

_mvn() { _maven_init; run "$_MAVEN_BIN" "${_MAVEN_ARGS[@]}" "$@"; }

# Generated settings.xml: the servers registered with _maven_server (tokens
# read from the environment, never written to disk) and an optional mirror.
_MAVEN_SERVERS=()
_MAVEN_MIRROR=""

# _maven_settings [MIRROR_URL] : settings with the `codeartifact` server.
_maven_settings() {
  [[ -n "${1:-}" ]] && _MAVEN_MIRROR="$1"
  _maven_server codeartifact aws CODEARTIFACT_AUTH_TOKEN
}

# _maven_server ID USERNAME TOKEN_VAR : adds a server and (re)writes settings.xml.
_maven_server() {
  [[ -n "${CICD_MAVEN_SETTINGS:-}" ]] && return 0
  local entry="$1|$2|$3" e f
  for e in "${_MAVEN_SERVERS[@]}"; do [[ "$e" == "$entry" ]] && entry=""; done
  [[ -n "$entry" ]] && _MAVEN_SERVERS+=("$entry")
  f="$(tmp_file .xml)"
  {
    echo '<settings xmlns="http://maven.apache.org/SETTINGS/1.0.0">'
    echo '  <servers>'
    local id user var
    for e in "${_MAVEN_SERVERS[@]}"; do
      IFS='|' read -r id user var <<< "$e"
      echo "    <server><id>${id}</id><username>${user}</username><password>\${env.${var}}</password></server>"
    done
    echo '  </servers>'
    if [[ -n "$_MAVEN_MIRROR" ]]; then
      echo "  <mirrors><mirror><id>codeartifact</id><mirrorOf>*</mirrorOf><url>${_MAVEN_MIRROR}</url></mirror></mirrors>"
    fi
    echo '</settings>'
  } > "$f"
  _maven_init
  # Replace the previous generated settings, if any.
  local -a args=() skip=0 a
  for a in "${_MAVEN_ARGS[@]}"; do
    if (( skip )); then skip=0; continue; fi
    if [[ "$a" == -s && -n "${_MAVEN_SETTINGS_FILE:-}" ]]; then skip=1; continue; fi
    args+=("$a")
  done
  _MAVEN_ARGS=("${args[@]}" -s "$f")
  _MAVEN_SETTINGS_FILE="$f"
}

# _maven_deploy ID URL : deploys the project to the repository ID at URL
# (its server must be registered with _maven_server).
_maven_deploy() {
  local id="$1" url="$2"
  if [[ "$CICD_IS_RELEASE" != true ]] && is_final_version "$CICD_PROJECT_VERSION"; then
    die_pre "Refusing to publish final version ${CICD_PROJECT_VERSION} outside a release tag pipeline (use a -SNAPSHOT version for development builds)."
  fi
  _maven_init
  log_info "Publishing ${CICD_PROJECT_VERSION} to ${url}"
  if is_dry_run; then
    run_mut "$_MAVEN_BIN" "${_MAVEN_ARGS[@]}" -DskipTests "-DaltDeploymentRepository=${id}::default::${url}" deploy
  else
    _mvn "${PUBLISH_EXTRA_ARGS[@]}" -DskipTests "-DaltDeploymentRepository=${id}::default::${url}" deploy
  fi
  report_set published_version "$CICD_PROJECT_VERSION"
}

tech_maven_ca_resolution() {
  ca_token
  _maven_settings "$(ca_endpoint maven "$CICD_CODEARTIFACT_REPOSITORY")"
}

# _maven_pom_version : project version parsed from pom.xml without Maven
# (deploy steps run on the base image). Own <version>, else the parent's.
_maven_pom_version() {
  awk '
    /<parent>/ { inparent = 1 }
    /<\/parent>/ { inparent = 0; next }
    /<(dependencies|dependencyManagement|build|profiles|modules|properties)>/ { exit }
    match($0, /<version>[^<]+<\/version>/) {
      v = substr($0, RSTART + 9, RLENGTH - 19)
      if (inparent) { parent = v } else { print v; found = 1; exit }
    }
    END { if (!found && parent != "") print parent }
  ' pom.xml | head -n1
}

tech_maven_version_get() {
  local v=""
  v="$(_maven_pom_version)"
  if [[ -z "$v" || "$v" == *'${'* ]]; then
    _maven_init
    v="$("$_MAVEN_BIN" "${_MAVEN_ARGS[@]}" -q -DforceStdout help:evaluate -Dexpression=project.version 2>/dev/null | tail -n1)"
    v="${v//$'\r'/}"
  fi
  [[ -n "$v" ]] || die_pre "Unable to read project.version from pom.xml"
  printf '%s' "$v"
}

tech_maven_version_set() {
  _mvn versions:set -DnewVersion="$1" -DgenerateBackupPoms=false -DprocessAllModules=true >&2
}

tech_maven_build()   { _mvn "$@" -DskipTests test-compile; }
tech_maven_test()    { _mvn "$@" verify; }

tech_maven_package() {
  _mvn "$@" -DskipTests package
  local -a files=()
  mapfile -t files < <(find_java_archives target)
  ((${#files[@]})) || die "No JAR/WAR produced under target/"
  artifacts_add java "${files[@]}"
}

tech_maven_sonar() {
  local -a args=() goals=()
  local p plugin="org.sonarsource.scanner.maven:sonar-maven-plugin"
  [[ -n "${CICD_SONAR_MAVEN_PLUGIN_VERSION:-}" ]] && plugin+=":${CICD_SONAR_MAVEN_PLUGIN_VERSION}"
  while IFS= read -r p; do args+=("-D$p"); done < <(sonar_props)
  if [[ ! -d target/classes ]]; then
    log_info "No compiled classes found: running 'verify' before the analysis"
    goals+=(verify)
  fi
  _mvn "$@" "${args[@]}" "${goals[@]}" "${plugin}:sonar"
}

tech_maven_publish_codeartifact() {
  ca_token
  _maven_settings
  _maven_deploy codeartifact "$(ca_endpoint maven "$1")"
}

tech_maven_publish_github() {
  _maven_server github "$GITHUB_PACKAGES_USER" GITHUB_PACKAGES_TOKEN
  _maven_deploy github "https://maven.pkg.github.com/${GITHUB_PACKAGES_REPO}"
}

# tech_maven_install : mvn install, without the tests, in the local Maven
# repository (INSTALL_MAVEN_REPOSITORY, else the one of Maven).
tech_maven_install() {
  local -a args=(-DskipTests)
  [[ -z "${INSTALL_MAVEN_REPOSITORY:-}" ]] || args+=("-Dmaven.repo.local=${INSTALL_MAVEN_REPOSITORY}")
  [[ "$CICD_ARTIFACT_VERSION" == "$CICD_PROJECT_VERSION" ]] || tech_maven_version_set "$CICD_ARTIFACT_VERSION"
  _mvn "${INSTALL_EXTRA_ARGS[@]}" "${args[@]}" install
  _install_done "${INSTALL_MAVEN_REPOSITORY:-${HOME}/.m2/repository}" \
    "Maven/Gradle: version ${CICD_ARTIFACT_VERSION}, from the local Maven repository (mavenLocal() in Gradle)"
}
