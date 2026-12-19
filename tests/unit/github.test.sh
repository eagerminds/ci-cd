# shellcheck shell=bash
# GitHub Actions adapter: context, OIDC with AWS, job summary, release token,
# and the local provider.

# _repo : a repository with one commit.
_repo() {
  [[ -n "$(git status --porcelain)" ]] || echo "1.0.0" > VERSION
  commit_all
}

_aws_mock() {
  mock aws '
case "$1 $2" in
  "sts get-caller-identity") echo "arn:aws:sts::123456789012:assumed-role/deploy/s"; [[ -n "${AWS_WEB_IDENTITY_TOKEN_FILE:-}" ]] && cp "$AWS_WEB_IDENTITY_TOKEN_FILE" "$TEST_TMP/token"; true ;;
  "sts assume-role") echo "AKIATEMP SECRET-TEMP SESSION-TEMP" ;;
esac'
}

test_context_of_a_push_to_a_branch() {
  _repo
  github_env 57 develop
  load_lib
  ctx_init
  assert_eq "$CTX_PROVIDER" github
  assert_eq "$CTX_REPO" eagerminds/demo-app
  assert_eq "$CTX_REPO_SLUG" demo-app
  assert_eq "$CTX_OWNER" eagerminds
  assert_eq "$CTX_BRANCH" develop
  assert_eq "$CTX_TAG" ""
  assert_eq "$CTX_BUILD_NUMBER" 57
  assert_eq "$CTX_COMMIT" "$GITHUB_SHA"
  assert_eq "$CTX_PIPELINE_URL" "https://github.com/eagerminds/demo-app/actions/runs/9057"
}

test_context_of_a_pull_request() {
  _repo
  github_env 3
  github_pr 12 feature/login main
  load_lib
  ctx_init
  assert_eq "$CTX_PR_ID" 12
  assert_eq "$CTX_BRANCH" feature/login
  assert_eq "$CTX_PR_DEST" main
  assert_eq "$(ctx_ref)" "PR #12 (feature/login -> main)"
}

test_context_of_a_tag() {
  _repo
  github_env 4
  github_tag v1.2.3
  load_lib
  ctx_init
  assert_eq "$CTX_TAG" v1.2.3
  assert_eq "$CTX_BRANCH" ""
}

test_project_dir_is_relative_to_the_workspace() {
  mkdir -p services/api
  echo '{"name":"api","version":"3.0.0"}' > services/api/package.json
  _repo
  github_env
  cd /
  run_cicd version --project-dir services/api --field project
  assert_status 0
  assert_eq "$OUT" "3.0.0"
}

test_local_provider_reads_the_origin() {
  _repo
  git remote add origin git@github.com:eagerminds/web-app.git
  load_lib
  ctx_init
  assert_eq "$CTX_PROVIDER" local
  assert_eq "$CTX_REPO" eagerminds/web-app
  assert_eq "$CTX_REPO_URL" https://github.com/eagerminds/web-app
  assert_eq "$CTX_BUILD_NUMBER" 0
}

test_unknown_provider_is_rejected() {
  export CICD_PROVIDER=jenkins
  run_cicd version
  assert_status 2
  assert_contains "$ERR" "CICD_PROVIDER"
}

test_aws_oidc_token_from_github() {
  echo "1.0.0" > VERSION
  _repo
  github_env 8
  aws_env
  _aws_mock
  load_lib
  ctx_init
  aws_auth 2> "$TEST_TMP/err"
  assert_called "curl -fsS --retry 3 -H Authorization: bearer REQUEST-TOKEN-SECRET https://token.actions.example/id?api-version=2.0&audience=sts.amazonaws.com"
  assert_eq "$(cat "$TEST_TMP/token")" "header.payload.signature"
  assert_eq "$AWS_ROLE_ARN" "arn:aws:iam::123456789012:role/deploy"
  assert_eq "$AWS_ROLE_SESSION_NAME" "github-demo-app-8"
  assert_not_contains "$(cat "$TEST_TMP/err")" "REQUEST-TOKEN-SECRET"
  assert_not_contains "$(cat "$TEST_TMP/err")" "header.payload.signature"
}

test_aws_temporary_credentials_need_no_warning() {
  _repo
  github_env
  export CICD_AWS_REGION=eu-west-1 AWS_ACCESS_KEY_ID=ASIATEMP AWS_SECRET_ACCESS_KEY=SECRET-KEY AWS_SESSION_TOKEN=SESSION-TOKEN
  _aws_mock
  load_lib
  ctx_init
  aws_auth 2> "$TEST_TMP/err"
  assert_contains "$(cat "$TEST_TMP/err")" "temporary credentials"
  assert_not_contains "$(cat "$TEST_TMP/err")" "WARN"
}

test_job_summary() {
  echo "1.0.0" > VERSION
  _repo
  github_env 5
  export GITHUB_STEP_SUMMARY="$TEST_TMP/summary.md"
  : > "$GITHUB_STEP_SUMMARY"
  run_cicd build
  assert_status 0
  assert_contains "$(cat "$GITHUB_STEP_SUMMARY")" '✅ `cicd build`'
}

test_release_pushes_with_the_git_token() {
  printf 'version=1.0.0-SNAPSHOT\n' > gradle.properties
  touch build.gradle
  git init -q --bare "$TEST_TMP/remote.git"
  git remote add origin "$TEST_TMP/remote.git"
  _repo
  git push -q origin main
  github_env 1 main
  # The credentials of actions/checkout v6+: a file included from .git/config.
  printf '[http "https://github.com/"]\n\textraheader = AUTHORIZATION: basic CHECKOUT\n' > "$TEST_TMP/checkout.config"
  git config --local "includeIf.gitdir:$(pwd)/.git.path" "$TEST_TMP/checkout.config"
  export CICD_GIT_TOKEN=ghs_APP-TOKEN-SECRET
  run_cicd release
  assert_status 0
  # The empty value drops the header of the checkout: git sends only the last one.
  local headers
  headers="$(git config --get-all http.https://github.com/.extraheader)"
  assert_contains "$headers" "AUTHORIZATION: basic CHECKOUT"
  assert_eq "$(tail -n 2 <<<"$headers")" "
AUTHORIZATION: basic $(printf 'x-access-token:%s' ghs_APP-TOKEN-SECRET | base64 | tr -d '\n')"
  assert_not_contains "$ERR" "ghs_APP-TOKEN-SECRET"
}
