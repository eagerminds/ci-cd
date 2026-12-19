# shellcheck shell=bash
# Technology detection, descriptor versions and adapter commands.

_detected() { run_cicd version --format json; jq -r .tech <<< "$OUT"; }

test_detection_order() {
  echo '<project><version>1.0.0</version></project>' > pom.xml
  echo '{"version":"1.0.0"}' > package.json
  assert_eq "$(_detected)" "maven" "pom.xml wins over package.json"
  rm pom.xml
  assert_eq "$(_detected)" "node"
  rm package.json
  echo 'version=1.0.0' > gradle.properties
  touch build.gradle.kts
  assert_eq "$(_detected)" "gradle"
  rm build.gradle.kts gradle.properties
  mkdir -p src/Api
  echo '<Project><PropertyGroup><Version>1.0.0</Version></PropertyGroup></Project>' > src/Api/Api.csproj
  assert_eq "$(_detected)" "dotnet"
  rm -rf src
  echo '{"name":"a/b","version":"1.0.0"}' > composer.json
  assert_eq "$(_detected)" "php"
  rm composer.json
  assert_eq "$(_detected)" "generic"
}

test_forced_technology() {
  echo '<project><version>1.0.0</version></project>' > pom.xml
  echo '{"version":"7.0.0"}' > package.json
  run_cicd version --tech node --field project
  assert_eq "$OUT" "7.0.0"
  run_cicd version --tech cobol
  assert_status 2
}

test_gradle_version_get_set() {
  printf 'group=tech.eagerminds\nversion=1.2.0-SNAPSHOT\n' > gradle.properties
  touch build.gradle
  load_lib
  ctx_init
  tech_detect
  assert_eq "$(tech_call version_get)" "1.2.0-SNAPSHOT"
  tech_call version_set 1.2.0
  assert_contains "$(cat gradle.properties)" "version=1.2.0"
  assert_contains "$(cat gradle.properties)" "group=tech.eagerminds"
}

test_dotnet_version_get_set() {
  cat > Directory.Build.props <<'EOF'
<Project>
  <PropertyGroup>
    <VersionPrefix>3.1.0</VersionPrefix>
    <VersionSuffix>dev</VersionSuffix>
  </PropertyGroup>
</Project>
EOF
  mkdir -p src/Api && echo '<Project Sdk="Microsoft.NET.Sdk"></Project>' > src/Api/Api.csproj
  load_lib
  ctx_init
  tech_detect
  assert_eq "$CICD_TECH_DETECTED" "dotnet"
  assert_eq "$(tech_call version_get)" "3.1.0-dev"
  tech_call version_set 3.1.0
  assert_contains "$(cat Directory.Build.props)" "<VersionPrefix>3.1.0</VersionPrefix>"
  assert_contains "$(cat Directory.Build.props)" "<VersionSuffix></VersionSuffix>"
  assert_eq "$(tech_call version_get)" "3.1.0"
}

test_php_version_from_composer_json() {
  echo '{"name":"a/b","version":"1.1.0"}' > composer.json
  load_lib
  ctx_init
  tech_detect
  assert_eq "$(tech_call version_source)" "descriptor"
  tech_call version_set 1.2.0
  assert_eq "$(jq -r .version composer.json)" "1.2.0"
}

test_maven_build_test_package_commands() {
  echo '<project><version>1.0.0-SNAPSHOT</version></project>' > pom.xml
  mock mvn 'if [[ " $* " == *" package "* ]]; then mkdir -p target; echo jar > target/demo-1.0.0.jar; echo src > target/demo-1.0.0-sources.jar; fi'
  run_cicd build
  assert_status 0
  assert_called "mvn -B -ntp -DskipTests test-compile"
  run_cicd test --args "-Pci -Dfoo=bar"
  assert_called "mvn -B -ntp -Pci -Dfoo=bar verify"
  run_cicd package
  assert_status 0
  assert_file .cicd/artifacts/demo-1.0.0.jar
  assert_no_file .cicd/artifacts/demo-1.0.0-sources.jar
  assert_contains "$(cat .cicd/artifacts/MANIFEST)" "java"
}

test_custom_command_overrides_adapter() {
  echo '<project><version>1.0.0</version></project>' > pom.xml
  mock mvn
  run_cicd build --command "echo custom-build > built.txt"
  assert_status 0
  assert_eq "$(cat built.txt)" "custom-build"
  assert_not_called "mvn"
}

test_node_static_package_angular_layout() {
  cat > package.json <<'EOF'
{"name":"web","version":"1.0.0","scripts":{"build":"ng build"}}
EOF
  echo '{}' > package-lock.json
  mock node 'echo v20.0.0'
  mock npm 'if [[ "$1" == run && "$2" == build ]]; then mkdir -p dist/web/browser; echo "<html>" > dist/web/browser/index.html; fi'
  run_cicd package
  assert_status 0
  assert_called "npm ci --no-audit --no-fund"
  assert_called "npm run build"
  assert_file .cicd/artifacts/static/index.html
}

test_node_package_without_static_output_is_not_an_error() {
  echo '{"name":"lib","version":"1.0.0","scripts":{"build":"tsc"}}' > package.json
  echo '{}' > package-lock.json
  mock node 'echo v20.0.0'
  mock npm
  run_cicd package
  assert_status 0
  assert_contains "$OUT$ERR" "No static output detected"
}

test_node_package_library_packs_the_publish_dir() {
  echo '{"name":"@eagerminds/lib","version":"1.0.0","scripts":{"build":"ng-packagr"}}' > package.json
  echo '{}' > package-lock.json
  mkdir -p dist
  mock node 'echo v20.0.0'
  mock npm 'if [[ "$1" == pack ]]; then echo eagerminds-lib-1.0.0.tgz; fi'
  CICD_NODE_PUBLISH_DIR=dist run_cicd package --kind library
  assert_status 0
  assert_called "npm pack ./dist --pack-destination"
}

test_node_install_runs_once_per_step() {
  echo '{"name":"web","version":"1.0.0","scripts":{"build":"x","test":"y"}}' > package.json
  echo '{}' > package-lock.json
  mock node
  mock npm
  run_cicd build
  run_cicd test
  assert_eq "$(grep -c 'npm ci' "$MOCK_LOG")" "1"
  assert_called "npm run test"
}

test_node_prefers_test_ci_script() {
  echo '{"name":"web","version":"1.0.0","scripts":{"test":"ng test","test:ci":"ng test --watch=false"}}' > package.json
  mock node
  mock npm
  run_cicd test
  assert_status 0
  assert_called "npm run test:ci"
}

test_generic_package_zip_and_static() {
  mkdir -p public && echo "<html>" > public/index.html
  echo "1.0.0" > VERSION
  commit_all
  run_cicd package
  assert_status 0
  assert_file .cicd/artifacts/static/index.html
  run_cicd package --kind app
  assert_status 0
  ls .cicd/artifacts/*.zip >/dev/null || fail "zip expected"
}

test_unsupported_operation_for_technology() {
  echo "1.0.0" > VERSION
  load_lib
  ctx_init
  tech_detect
  ( tech_call ca_resolution ) 2>/dev/null && fail "generic has no ca_resolution"
  return 0
}
