# shellcheck shell=bash
# Version arithmetic and version model.

test_ver_core_and_suffix() {
  load_lib
  assert_eq "$(ver_core 1.2.3-SNAPSHOT)" "1.2.3"
  assert_eq "$(ver_suffix 1.2.3-SNAPSHOT)" "SNAPSHOT"
  assert_eq "$(ver_core 2.0)" "2.0"
  assert_eq "$(ver_suffix 1.4.1-dev.57)" "dev.57"
  ver_valid "1.2.3.4" || fail "4 components should be valid"
  ! ver_valid "v1.2.3" || fail "prefix must be invalid"
  ! ver_valid "1.2.3_x" || fail "underscore must be invalid"
}

test_ver_bump_keeps_components() {
  load_lib
  assert_eq "$(ver_bump 1.2.3 patch)" "1.2.4"
  assert_eq "$(ver_bump 1.2.3 minor)" "1.3.0"
  assert_eq "$(ver_bump 1.2.3 major)" "2.0.0"
  assert_eq "$(ver_bump 1.2.3-SNAPSHOT patch)" "1.2.4"
  assert_eq "$(ver_bump 1.2 patch)" "1.3" "Maven two-component versions"
  assert_eq "$(ver_bump 1.9 major)" "2.0"
}

test_ver_compare() {
  load_lib
  assert_eq "$(ver_compare 1.10.0 1.9.9)" "1"
  assert_eq "$(ver_compare 1.2 1.2.0)" "0"
  assert_eq "$(ver_compare 0.9.0 1.0.0)" "-1"
}

test_release_tag_version() {
  load_lib
  assert_eq "$(release_tag_version v1.2.3)" "1.2.3"
  assert_eq "$(release_tag_version 1.2.3)" ""
  assert_eq "$(release_tag_version vfoo)" ""
  assert_eq "$(CICD_TAG_PREFIX=release- release_tag_version release-2.0.0)" "2.0.0"
}

test_artifact_version_snapshot_build() {
  cat > pom.xml <<'EOF'
<project>
  <parent><groupId>g</groupId><artifactId>p</artifactId><version>9.9.9</version></parent>
  <artifactId>demo</artifactId>
  <version>1.4.0-SNAPSHOT</version>
  <dependencies><dependency><version>3.0.0</version></dependency></dependencies>
</project>
EOF
  commit_all
  github_env 57
  run_cicd version
  assert_status 0
  assert_eq "$OUT" "1.4.0-dev.57"
  run_cicd version --field project
  assert_eq "$OUT" "1.4.0-SNAPSHOT"
}

test_maven_version_inherited_from_parent() {
  cat > pom.xml <<'EOF'
<project>
  <parent>
    <groupId>g</groupId>
    <artifactId>p</artifactId>
    <version>2.1.0-SNAPSHOT</version>
  </parent>
  <artifactId>child</artifactId>
  <dependencies><dependency><version>3.0.0</version></dependency></dependencies>
</project>
EOF
  run_cicd version --field project
  assert_eq "$OUT" "2.1.0-SNAPSHOT"
}

test_artifact_version_final_descriptor_bumps_patch() {
  echo '{"name":"web","version":"2.3.0"}' > package.json
  commit_all
  github_env 7
  run_cicd version
  assert_eq "$OUT" "2.3.1-dev.7" "origin cannot be queried: counts as released"
}

test_release_tag_build_uses_tag_version() {
  echo '{"name":"web","version":"2.3.0"}' > package.json
  commit_all
  github_env 8
  github_tag v2.3.0
  run_cicd version --format env
  assert_status 0
  assert_contains "$OUT" "CICD_ARTIFACT_VERSION=2.3.0"
  assert_contains "$OUT" "CICD_IS_RELEASE=true"
}

test_release_tag_mismatch_fails() {
  echo '{"name":"web","version":"2.3.0"}' > package.json
  commit_all
  github_env
  github_tag v2.4.0
  run_cicd version
  assert_status 3
  assert_contains "$ERR" "does not match the project version"
}

test_tag_versioned_project() {
  echo '{"name":"eagerminds/lib"}' > composer.json
  commit_all
  git tag v0.3.0
  git tag v0.10.0
  git tag v1.0.0-rc.1
  github_env 3
  run_cicd version --field project
  assert_eq "$OUT" "0.10.0" "highest final tag"
  run_cicd version
  assert_eq "$OUT" "0.10.1-dev.3"
}

test_explicit_version_override() {
  echo "1.0.0" > VERSION
  export CICD_VERSION=5.5.5
  run_cicd version
  assert_eq "$OUT" "5.5.5"
}

test_version_json_format() {
  echo "3.1.0-dev" > VERSION
  run_cicd version --format json
  assert_eq "$(jq -r .tech <<< "$OUT")" "generic"
  assert_eq "$(jq -r .project_version <<< "$OUT")" "3.1.0-dev"
  assert_eq "$(jq -r .is_release <<< "$OUT")" "false"
}

test_development_versions_order_by_build_number() {
  echo "1.4.0" > VERSION
  commit_all
  github_env 100
  run_cicd version
  assert_eq "$OUT" "1.4.1-dev.100" "numeric identifier: SemVer orders dev.100 after dev.57"
}

test_unreleased_final_version_prepares_that_release() {
  git init -q --bare "$TEST_TMP/remote.git"
  git remote add origin "$TEST_TMP/remote.git"
  echo '{"name":"web","version":"2.3.0"}' > package.json
  commit_all
  git push -q origin main
  github_env 7
  run_cicd version
  assert_eq "$OUT" "2.3.0-dev.7" "2.3.0 not released yet: the builds precede it"
  git tag v2.3.0 && git push -q origin v2.3.0 && git tag -d v2.3.0 >/dev/null
  rm -rf .cicd
  run_cicd version
  assert_eq "$OUT" "2.3.1-dev.7" "v2.3.0 on origin (not fetched): the builds prepare the next patch"
}
