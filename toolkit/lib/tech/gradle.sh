# shellcheck shell=bash
# Gradle adapter (build.gradle[.kts]). Uses ./gradlew when present.
# The version must be declared in gradle.properties (`version=1.2.3-SNAPSHOT`).
#   CICD_SONAR_GRADLE_PLUGIN_VERSION   plugin injected when the build does not
#                                      apply org.sonarqube itself

tech_gradle_detect() {
  [[ -f build.gradle || -f build.gradle.kts || -f settings.gradle || -f settings.gradle.kts ]]
}
tech_gradle_version_source() { echo descriptor; }
tech_gradle_dev_suffix() { echo "-SNAPSHOT"; }

_GRADLE_INIT_ARGS=()

_gradle() {
  local bin=gradle
  if [[ -x ./gradlew ]]; then bin=./gradlew; else require_cmd gradle; fi
  run "$bin" --no-daemon --console=plain "${_GRADLE_INIT_ARGS[@]}" "$@"
}

_gradle_init_script() {
  local f
  f="$(tmp_file .gradle)"
  cat > "$f"
  _GRADLE_INIT_ARGS+=(--init-script "$f")
}

tech_gradle_ca_resolution() {
  ca_token
  CICD_CA_MAVEN_URL="$(ca_endpoint maven "$CICD_CODEARTIFACT_REPOSITORY")"
  export CICD_CA_MAVEN_URL
  _gradle_init_script <<'EOF'
allprojects {
  repositories {
    maven {
      name = 'codeartifact'
      url = uri(System.getenv('CICD_CA_MAVEN_URL'))
      credentials { username = 'aws'; password = System.getenv('CODEARTIFACT_AUTH_TOKEN') }
    }
  }
}
EOF
}

tech_gradle_version_get() {
  local v=""
  [[ -f gradle.properties ]] && v="$(sed -nE 's/^[[:space:]]*version[[:space:]]*=[[:space:]]*([^[:space:]]+).*/\1/p' gradle.properties | head -n1)"
  [[ -n "$v" ]] || die_pre "Gradle projects must declare 'version=<x.y.z>' in gradle.properties."
  printf '%s' "$v"
}

tech_gradle_version_set() {
  sed_inplace "s/^([[:space:]]*version[[:space:]]*=[[:space:]]*).*/\1$1/" gradle.properties
}

tech_gradle_build() { _gradle "$@" classes testClasses; }
tech_gradle_test()  { _gradle "$@" check; }

tech_gradle_package() {
  _gradle "$@" assemble
  local -a files=()
  mapfile -t files < <(find_java_archives build/libs)
  ((${#files[@]})) || die "No JAR/WAR produced under build/libs/"
  artifacts_add java "${files[@]}"
}

tech_gradle_sonar() {
  local -a args=()
  local p
  while IFS= read -r p; do args+=("-D$p"); done < <(sonar_props)
  if ! grep -qs 'org.sonarqube' build.gradle build.gradle.kts settings.gradle settings.gradle.kts; then
    export CICD_SONAR_GRADLE_PLUGIN_VERSION="${CICD_SONAR_GRADLE_PLUGIN_VERSION:-5.1.0.4882}"
    _gradle_init_script <<'EOF'
initscript {
  repositories { gradlePluginPortal() }
  dependencies { classpath "org.sonarsource.scanner.gradle:sonarqube-gradle-plugin:${System.getenv('CICD_SONAR_GRADLE_PLUGIN_VERSION')}" }
}
rootProject { apply plugin: org.sonarqube.gradle.SonarQubePlugin }
EOF
  fi
  _gradle "$@" "${args[@]}" check sonar
}

# _gradle_publish NAME URL USERNAME TOKEN_VAR : publishes every maven-publish
# publication to the repository NAME at URL (credentials from the environment).
_gradle_publish() {
  local name="$1" url="$2" user="$3" var="$4" task
  if [[ "$CICD_IS_RELEASE" != true ]] && is_final_version "$CICD_PROJECT_VERSION"; then
    die_pre "Refusing to publish final version ${CICD_PROJECT_VERSION} outside a release tag pipeline."
  fi
  grep -qsE "maven-publish" build.gradle build.gradle.kts ./*/build.gradle ./*/build.gradle.kts \
    || die_pre "No 'maven-publish' plugin found. Libraries must declare their publications with maven-publish."
  export CICD_PUBLISH_URL="$url" CICD_PUBLISH_USER="$user" CICD_PUBLISH_TOKEN_VAR="$var"
  _gradle_init_script <<GRADLE
allprojects {
  plugins.withId('maven-publish') {
    publishing {
      repositories {
        maven {
          name = '${name}'
          url = uri(System.getenv('CICD_PUBLISH_URL'))
          credentials { username = System.getenv('CICD_PUBLISH_USER'); password = System.getenv(System.getenv('CICD_PUBLISH_TOKEN_VAR')) }
        }
      }
    }
  }
}
GRADLE
  task="publishAllPublicationsTo${name^}Repository"
  log_info "Publishing ${CICD_PROJECT_VERSION} to ${url}"
  if is_dry_run; then
    run_mut gradle "$task"
  else
    _gradle "${PUBLISH_EXTRA_ARGS[@]}" "$task"
  fi
  report_set published_version "$CICD_PROJECT_VERSION"
}

tech_gradle_publish_codeartifact() {
  ca_token
  _gradle_publish codeartifact "$(ca_endpoint maven "$1")" aws CODEARTIFACT_AUTH_TOKEN
}

tech_gradle_publish_github() {
  _gradle_publish github "https://maven.pkg.github.com/${GITHUB_PACKAGES_REPO}" "$GITHUB_PACKAGES_USER" GITHUB_PACKAGES_TOKEN
}

# tech_gradle_install : gradle publishToMavenLocal (the publications of
# maven-publish) in the local Maven repository.
tech_gradle_install() {
  grep -qsE "maven-publish" build.gradle build.gradle.kts ./*/build.gradle ./*/build.gradle.kts \
    || die_pre "No 'maven-publish' plugin found: libraries declare their publications with maven-publish."
  local -a args=()
  [[ -z "${INSTALL_MAVEN_REPOSITORY:-}" ]] || args+=("-Dmaven.repo.local=${INSTALL_MAVEN_REPOSITORY}")
  [[ "$CICD_ARTIFACT_VERSION" == "$CICD_PROJECT_VERSION" ]] || tech_gradle_version_set "$CICD_ARTIFACT_VERSION"
  _gradle "${INSTALL_EXTRA_ARGS[@]}" "${args[@]}" publishToMavenLocal
  _install_done "${INSTALL_MAVEN_REPOSITORY:-${HOME}/.m2/repository}" \
    "Maven/Gradle: version ${CICD_ARTIFACT_VERSION}, from the local Maven repository (mavenLocal() in Gradle)"
}
