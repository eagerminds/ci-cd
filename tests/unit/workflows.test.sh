# shellcheck shell=bash
# The reusable workflows: the scripts of their steps, run as the runner would.

# _step WORKFLOW JOB STEP_NAME : prints the run script of a step.
_step() {
  yq -r ".jobs.\"$2\".steps[] | select(.name == \"$3\") | .run" "$REPO_ROOT/.github/workflows/$1"
}

# _manifest DEPLOYS : runs the step that reads .cicd/projects.json; its outputs
# in $TEST_TMP/output.
_manifest() {
  : > "$TEST_TMP/output"
  STATUS=0
  MANIFEST=.cicd/projects.json DEPLOYS="${1:-}" GITHUB_OUTPUT="$TEST_TMP/output" \
    bash -c "$(_step projects.yml prepare 'Projects of the manifest')" > "$TEST_TMP/stdout" 2>&1 || STATUS=$?
  OUT="$(cat "$TEST_TMP/stdout")"
}

_projects() { sed -n 's/^projects=//p' "$TEST_TMP/output"; }

test_workflow_projects_matrix_of_the_manifest() {
  mkdir -p .cicd build/java build/docs
  cat > .cicd/projects.json <<'JSON'
{ "projects": [
  { "name": "java-client", "dir": "build/java", "version": "2.1.0-dev.7" },
  { "name": "docs", "dir": "build/docs", "publish": false, "image": "node:26", "env": { "CICD_STATIC_DIR": "dist" } } ] }
JSON
  _manifest $'docs: s3 --bucket docs --distribution-id E1  \n# comment\n'
  assert_status 0
  local projects
  projects="$(_projects)"
  assert_eq "$(jq -r '.[0] | [.name, .dir, .version, .image, .env, .publish, .deploy] | join("|")' <<< "$projects")" \
    'java-client|build/java|2.1.0-dev.7|auto|{}|true|'
  assert_eq "$(jq -r '.[1] | [.image, .env, .publish, .deploy] | join("|")' <<< "$projects")" \
    'node:26|{"CICD_STATIC_DIR":"dist"}|false|s3 --bucket docs --distribution-id E1'
  assert_contains "$(cat "$TEST_TMP/output")" $'paths<<EOF_PATHS\n.cicd-projects.json\n.cicd/projects.json\nbuild/java\nbuild/docs\nEOF_PATHS'
  assert_eq "$(jq -c 'map(.name)' .cicd-projects.json)" '["java-client","docs"]' "the root of the artifact"
  assert_contains "$OUT" "docs  build/docs  node:26  (not published)  deploy: s3 --bucket docs"
}

test_workflow_projects_rejects_invalid_manifests() {
  _manifest
  assert_status 2
  assert_contains "$OUT" "left no manifest .cicd/projects.json"
  mkdir -p .cicd lib
  echo '{"projects":[{"name":"a","dir":"../x"}]}' > .cicd/projects.json
  _manifest
  assert_status 2
  assert_contains "$OUT" "'../x' is not a directory of the repository"
  echo '{"projects":[{"name":"a","dir":"lib"},{"name":"a","dir":"lib"}]}' > .cicd/projects.json
  _manifest
  assert_status 2
  assert_contains "$OUT" "Duplicated project names"
  echo '{"projects":[{"name":"a","dir":"missing"}]}' > .cicd/projects.json
  _manifest
  assert_status 2
  assert_contains "$OUT" "missing does not exist"
  echo '{"projects":[{"dir":"lib"}]}' > .cicd/projects.json
  _manifest
  assert_status 2
  assert_contains "$OUT" "Invalid manifest"
  echo '{"projects":[{"name":"a","dir":"lib"}]}' > .cicd/projects.json
  _manifest 'b: github-pages'
  assert_status 2
  assert_contains "$OUT" "deploy names projects that are not in the manifest: b"
  _manifest 'a github-pages'
  assert_status 2
  assert_contains "$OUT" "Invalid line of deploy"
}

test_workflow_project_variables_of_the_project() {
  : > "$TEST_TMP/env"
  STATUS=0
  PROJECT_ENV='{"CICD_NODE_PUBLISH_DIR":"dist","FOO":"a b\nc","N":3}' GITHUB_ENV="$TEST_TMP/env" CICD_FORWARD_ENV=BAR \
    bash -c "$(_step project.yml project 'Variables of the project')" > "$TEST_TMP/stdout" 2>&1 || STATUS=$?
  assert_status 0
  local env
  env="$(cat "$TEST_TMP/env")"
  assert_contains "$env" $'CICD_NODE_PUBLISH_DIR<<EOF_'
  assert_contains "$env" $'\ndist\nEOF_'
  assert_contains "$env" $'\na b\nc\nEOF_'
  assert_contains "$env" $'\n3\nEOF_'
  assert_contains "$env" "CICD_FORWARD_ENV=BAR,FOO,N"
  PROJECT_ENV='{"GITHUB_TOKEN":"x"}' GITHUB_ENV="$TEST_TMP/env" \
    bash -c "$(_step project.yml project 'Variables of the project')" > "$TEST_TMP/stdout" 2>&1 && fail "GITHUB_TOKEN was accepted"
  assert_contains "$(cat "$TEST_TMP/stdout")" "Invalid variable 'GITHUB_TOKEN'"
}
