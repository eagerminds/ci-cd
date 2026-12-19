# shellcheck shell=bash
# cicd install: the library in the local repository of its ecosystem.

_repo() { printf '%s' "$HOME/.cicd/repository"; }

test_install_maven_in_the_local_maven_repository() {
  echo '<project><version>1.2.0-SNAPSHOT</version></project>' > pom.xml
  commit_all
  mock mvn
  run_cicd install --maven-repository m2
  assert_status 0
  assert_called "mvn -B -ntp -DskipTests -Dmaven.repo.local=${PWD}/m2 install"
  assert_not_called "versions:set"
  assert_contains "$ERR" "version 1.2.0-SNAPSHOT, from the local Maven repository"
}

test_install_maven_with_another_version() {
  echo '<project><version>1.2.0-SNAPSHOT</version></project>' > pom.xml
  commit_all
  mock mvn
  CICD_VERSION=1.2.0-dev.4 run_cicd install
  assert_status 0
  assert_called "versions:set -DnewVersion=1.2.0-dev.4"
  assert_called "mvn -B -ntp -DskipTests install"
}

test_install_gradle_needs_maven_publish() {
  printf 'version=1.0.0-SNAPSHOT\n' > gradle.properties
  echo "plugins { id 'java' }" > build.gradle
  commit_all
  mock gradle
  run_cicd install
  assert_status 3
  assert_contains "$ERR" "maven-publish"
  echo "plugins { id 'java-library'; id 'maven-publish' }" > build.gradle
  run_cicd install
  assert_status 0
  assert_called "gradle --no-daemon --console=plain publishToMavenLocal"
}

_mock_npm_pack() {
  mock node
  mock npm 'case "$1" in
  pack) name="$(jq -r .name "$2/package.json" | tr -d @ | tr / -)-$(jq -r .version "$2/package.json").tgz"; touch "$4/$name"; echo "$name" ;;
  version) jq --arg v "$2" ".version=\$v" package.json > p && mv p package.json ;;
esac'
}

test_install_npm_package_as_a_tarball() {
  echo '{"name":"@eagerminds/ui-kit","version":"2.0.0"}' > package.json
  echo '{}' > package-lock.json
  commit_all
  _mock_npm_pack
  run_cicd install
  assert_status 0
  assert_file "$(_repo)/npm/eagerminds-ui-kit-2.0.0.tgz"
  assert_contains "$ERR" "npm install $(_repo)/npm/eagerminds-ui-kit-2.0.0.tgz"
  assert_eq "$(jq -r .version package.json)" "2.0.0"
}

test_install_npm_workspace_packs_every_public_package() {
  echo '{"name":"tools","private":true,"version":"3.0.0","workspaces":["packages/*"]}' > package.json
  echo '{}' > package-lock.json
  mkdir -p packages/core packages/e2e
  echo '{"name":"@eagerminds/core","version":"3.0.0"}' > packages/core/package.json
  echo '{"name":"e2e","private":true,"version":"3.0.0"}' > packages/e2e/package.json
  commit_all
  _mock_npm_pack
  run_cicd install --repository repo
  assert_status 0
  assert_file "$PWD/repo/npm/eagerminds-core-3.0.0.tgz"
  assert_not_called "npm pack ./packages/e2e"
}

test_install_npm_publish_dir_is_packed_as_a_folder() {
  echo '{"name":"orders-angular","version":"0.0.0","scripts":{"build":"ng-packagr"}}' > package.json
  echo '{}' > package-lock.json
  mkdir -p dist && echo '{"name":"@eagerminds/orders-angular","version":"2.0.0"}' > dist/package.json
  commit_all
  _mock_npm_pack
  CICD_VERSION=2.0.0 CICD_NODE_PUBLISH_DIR=dist run_cicd install
  assert_status 0
  # "npm pack dist" would pack the package "dist" of the registry.
  assert_called "npm pack ./dist --pack-destination"
  assert_file "$(_repo)/npm/eagerminds-orders-angular-2.0.0.tgz"
}

test_install_npm_private_package_is_refused() {
  echo '{"name":"web","version":"1.0.0","private":true}' > package.json
  echo '{}' > package-lock.json
  commit_all
  _mock_npm_pack
  run_cicd install
  assert_status 3
  assert_contains "$ERR" "The package is private"
}

test_install_php_library_in_a_composer_artifact_repository() {
  printf '{"name":"eagerminds/orders-client","require":{"php":">=8.2"}}\n' > composer.json
  mkdir -p src vendor/x && echo '<?php' > src/Client.php && echo x > vendor/x/a
  commit_all
  CICD_VERSION=2.1.0 run_cicd install
  assert_status 0
  local zip
  zip="$(_repo)/composer/eagerminds-orders-client-2.1.0.zip"
  assert_file "$zip"
  assert_eq "$(unzip -p "$zip" composer.json | jq -r .version)" "2.1.0"
  assert_contains "$(unzip -l "$zip")" "src/Client.php"
  assert_not_contains "$(unzip -l "$zip")" "vendor/"
  assert_contains "$ERR" "composer require eagerminds/orders-client:2.1.0"
  assert_eq "$(jq -r '.version // "none"' composer.json)" "none"
}

test_install_swift_package_copies_the_sources() {
  echo '// swift-tools-version:6.0' > Package.swift
  mkdir -p Sources/OrdersClient .build/debug && echo 'struct A {}' > Sources/OrdersClient/A.swift && touch .build/debug/x
  commit_all
  mock swift 'echo "{\"name\":\"OrdersClient\"}"'
  CICD_VERSION=1.4.0 run_cicd install
  assert_status 0
  local dest
  dest="$(_repo)/swift/OrdersClient/1.4.0/OrdersClient"
  assert_file "$dest/Package.swift"
  assert_file "$dest/Sources/OrdersClient/A.swift"
  [[ ! -e "$dest/.build" ]] || fail ".build was installed"
  assert_contains "$ERR" ".package(path: \"${dest}\")"
}

test_install_generic_artifacts() {
  echo "1.0.0" > VERSION
  echo 'echo hi' > tool.sh
  commit_all
  run_cicd install
  assert_status 0
  assert_file "$(_repo)/generic/project/1.0.0/project-1.0.0.zip"
}

test_install_dry_run_installs_nothing() {
  echo '<project><version>1.2.0-SNAPSHOT</version></project>' > pom.xml
  commit_all
  mock mvn
  run_cicd install --dry-run
  assert_status 0
  assert_not_called "install"
  assert_contains "$ERR" "would be installed"
}

test_install_as_root_gives_the_files_to_the_owner_of_the_repository() {
  echo '{"name":"@eagerminds/ui-kit","version":"2.0.0"}' > package.json
  echo '{}' > package-lock.json
  commit_all
  _mock_npm_pack
  mock id 'echo 0'
  mock stat 'echo 1000:1000'
  mock chown
  run_cicd install --repository repo
  assert_status 0
  assert_called "chown 1000:1000 ${PWD}/repo"
  assert_called "${PWD}/repo/npm/eagerminds-ui-kit-2.0.0.tgz"
}
