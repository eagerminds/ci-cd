# shellcheck shell=bash
# Release flow against a real (local bare) git remote.

_with_remote() {
  git init -q --bare "$TEST_TMP/remote.git"
  git remote add origin "$TEST_TMP/remote.git"
  commit_all
  git push -q origin main
}

test_release_gradle_snapshot() {
  printf 'version=1.2.0-SNAPSHOT\n' > gradle.properties
  touch build.gradle
  _with_remote
  github_env 1 main
  run_cicd release
  assert_status 0
  assert_eq "$(git --git-dir="$TEST_TMP/remote.git" tag)" "v1.2.0"
  assert_eq "$(git --git-dir="$TEST_TMP/remote.git" show v1.2.0:gradle.properties)" "version=1.2.0"
  assert_eq "$(git --git-dir="$TEST_TMP/remote.git" show main:gradle.properties)" "version=1.2.1-SNAPSHOT"
  assert_contains "$(git --git-dir="$TEST_TMP/remote.git" log -1 --format=%s main)" "[skip ci]"
  assert_contains "$(git --git-dir="$TEST_TMP/remote.git" log -1 --format=%s v1.2.0)" "chore(release): 1.2.0"
  assert_contains "$(cat .cicd/release.env)" "RELEASE_VERSION=1.2.0"
}

test_release_node_without_dev_version() {
  echo '{"name":"web","version":"2.0.0"}' > package.json
  mock npm 'v="$2"; jq --arg v "$v" ".version=\$v" package.json > p.tmp && mv p.tmp package.json'
  _with_remote
  git tag v2.0.0 && git push -q origin v2.0.0
  github_env 1 main
  run_cicd release --increment minor
  assert_status 0
  assert_contains "$(git --git-dir="$TEST_TMP/remote.git" tag)" "v2.1.0"
  assert_eq "$(git --git-dir="$TEST_TMP/remote.git" show main:package.json | jq -r .version)" "2.1.0"
}

test_release_unreleased_final_version_is_released_as_is() {
  echo '{"name":"web","version":"1.0.0"}' > package.json
  _with_remote
  github_env 1 main
  run_cicd release
  assert_status 0
  assert_eq "$(git --git-dir="$TEST_TMP/remote.git" tag)" "v1.0.0"
}

test_release_tag_versioned_project_only_tags() {
  echo '{"name":"eagerminds/lib"}' > composer.json
  _with_remote
  git tag v0.3.0 && git push -q origin v0.3.0
  local before
  before="$(git rev-parse HEAD)"
  github_env 1 main
  run_cicd release
  assert_status 0
  assert_contains "$(git --git-dir="$TEST_TMP/remote.git" tag)" "v0.3.1"
  assert_eq "$(git --git-dir="$TEST_TMP/remote.git" rev-parse main)" "$before" "no commits for tag-versioned projects"
}

test_release_dry_run_changes_nothing() {
  printf 'version=1.2.0-SNAPSHOT\n' > gradle.properties
  touch build.gradle
  _with_remote
  github_env 1 main
  run_cicd release --dry-run
  assert_status 0
  assert_contains "$ERR" "Release version:   1.2.0"
  assert_contains "$ERR" "Next dev version:  1.2.1-SNAPSHOT"
  assert_eq "$(git tag)" ""
  assert_eq "$(cat gradle.properties)" "version=1.2.0-SNAPSHOT"
}

test_release_rejects_branch() {
  printf 'version=1.2.0-SNAPSHOT\n' > gradle.properties
  touch build.gradle
  _with_remote
  github_env 1 feature/x
  run_cicd release
  assert_status 3
  assert_contains "$ERR" "not allowed to release"
}

test_release_rejects_dirty_tree() {
  printf 'version=1.2.0-SNAPSHOT\n' > gradle.properties
  touch build.gradle
  _with_remote
  echo "version=9.9.9" > gradle.properties
  github_env 1 main
  run_cicd release
  assert_status 3
  assert_contains "$ERR" "uncommitted changes"
}

test_release_rejects_existing_tag_and_lower_versions() {
  printf 'version=1.2.0-SNAPSHOT\n' > gradle.properties
  touch build.gradle
  _with_remote
  git tag v1.3.0 && git push -q origin v1.3.0
  github_env 1 main
  run_cicd release
  assert_status 3
  assert_contains "$ERR" "must be greater than the latest release 1.3.0"
}

test_release_rejects_moved_branch() {
  printf 'version=1.2.0-SNAPSHOT\n' > gradle.properties
  touch build.gradle
  _with_remote
  # Somebody pushes meanwhile.
  git clone -q "$TEST_TMP/remote.git" "$TEST_TMP/other"
  (cd "$TEST_TMP/other" && echo x > x && git add x && git commit -qm other && git push -q origin main)
  github_env 1 main
  run_cicd release
  assert_status 3
  assert_contains "$ERR" "moved on origin"
}

test_release_custom_dev_suffix_for_dotnet() {
  echo '<Project><PropertyGroup><Version>4.0.0</Version></PropertyGroup></Project>' > Directory.Build.props
  echo '<Project Sdk="Microsoft.NET.Sdk"></Project>' > App.csproj
  _with_remote
  github_env 1 main
  run_cicd release --dev-suffix=-dev
  assert_status 0
  assert_contains "$(git --git-dir="$TEST_TMP/remote.git" show main:Directory.Build.props)" "<Version>4.0.1-dev</Version>"
  assert_contains "$(git --git-dir="$TEST_TMP/remote.git" show v4.0.0:Directory.Build.props)" "<Version>4.0.0</Version>"
}

_workspace() {
  echo '{"name":"tools","private":true,"version":"2.0.0","workspaces":["packages/*"]}' > package.json
  echo '{}' > package-lock.json
  mkdir -p packages/core packages/java packages/e2e
  echo '{"name":"@eagerminds/core","version":"2.0.0"}' > packages/core/package.json
  echo '{"name":"@eagerminds/java","version":"2.0.0","dependencies":{"@eagerminds/core":"^2.0.0","yaml":"^2.8.0"},"peerDependencies":{"@eagerminds/core":">=2.0.0"}}' > packages/java/package.json
  echo '{"name":"e2e","private":true,"version":"2.0.0","devDependencies":{"@eagerminds/java":"workspace:*"}}' > packages/e2e/package.json
}

test_release_npm_workspace_in_lockstep() {
  _workspace
  mock npm
  _with_remote
  git tag v2.0.0 && git push -q origin v2.0.0
  github_env 1 main
  run_cicd release --increment major
  assert_status 0
  local remote="$TEST_TMP/remote.git"
  assert_contains "$(git --git-dir="$remote" tag)" "v3.0.0"
  assert_eq "$(git --git-dir="$remote" show v3.0.0:package.json | jq -r .version)" "3.0.0"
  assert_eq "$(git --git-dir="$remote" show v3.0.0:packages/core/package.json | jq -r .version)" "3.0.0"
  local java
  java="$(git --git-dir="$remote" show v3.0.0:packages/java/package.json)"
  assert_eq "$(jq -r .version <<< "$java")" "3.0.0"
  assert_eq "$(jq -r '.dependencies["@eagerminds/core"]' <<< "$java")" "^3.0.0"
  assert_eq "$(jq -r '.peerDependencies["@eagerminds/core"]' <<< "$java")" ">=3.0.0"
  assert_eq "$(jq -r '.dependencies.yaml' <<< "$java")" "^2.8.0"
  assert_eq "$(git --git-dir="$remote" show v3.0.0:packages/e2e/package.json | jq -r '.devDependencies["@eagerminds/java"]')" "workspace:*"
  assert_called "npm install --package-lock-only --ignore-scripts --no-audit --no-fund"
}

test_release_changelog_needs_the_section_of_the_version() {
  echo '{"name":"web","version":"2.1.0"}' > package.json
  printf '# Changelog\n\n## 2.0.0\n\n- First.\n' > CHANGELOG.md
  _with_remote
  git tag v2.0.0 && git push -q origin v2.0.0
  github_env 1 main
  run_cicd release --changelog --dry-run
  assert_status 3
  assert_contains "$ERR" "CHANGELOG.md has no section of 2.1.0"
  printf '# Changelog\n\n## [2.1.0] - 2026-12-17\n\n- Second.\n\n## 2.0.0\n' > CHANGELOG.md
  commit_all changelog
  git push -q origin main
  CICD_RELEASE_CHANGELOG=true run_cicd release --dry-run
  assert_status 0
  assert_contains "$ERR" "CHANGELOG.md has the section of 2.1.0"
}
