# shellcheck shell=bash
# deploy/rollback github-pages against a real bare repository as origin.

REMOTE=""

# _pages_project : repository with origin and a site in .cicd/artifacts/static.
_pages_project() {
  REMOTE="$TEST_TMP/remote.git"
  git init -q --bare "$REMOTE"
  git remote add origin "$REMOTE"
  echo '1.0.0' > VERSION
  echo '.cicd/' > .gitignore
  commit_all
  git push -q origin main
  github_env 42
  export CICD_ENVIRONMENT=github-pages
  _site '<h1>v1</h1>' _app.js
}

# _site HTML [FILE...] : the site to deploy.
_site() {
  local f
  rm -rf .cicd/artifacts/static
  mkdir -p .cicd/artifacts/static
  echo "$1" > .cicd/artifacts/static/index.html
  shift
  for f in "$@"; do echo "$f" > ".cicd/artifacts/static/$f"; done
}

# remote_files : files of the Pages branch of origin.
remote_files() { git --git-dir="$REMOTE" ls-tree -r --name-only gh-pages | paste -sd' ' -; }
remote_show() { git --git-dir="$REMOTE" show "gh-pages:$1"; }
remote_log() { git --git-dir="$REMOTE" log --format=%s gh-pages | paste -sd'|' -; }

test_deploy_github_pages_creates_the_branch() {
  _pages_project
  run_cicd deploy github-pages --version 1.0.0
  assert_status 0
  assert_eq "$(remote_files)" ".nojekyll _app.js index.html"
  assert_eq "$(remote_log)" "Deploy 1.0.0"
  local msg
  msg="$(git --git-dir="$REMOTE" log -1 --format=%B gh-pages)"
  assert_contains "$msg" "Cicd-Version: 1.0.0"
  assert_contains "$msg" "Cicd-Commit: $(git rev-parse HEAD)"
  assert_eq "$(git --git-dir="$REMOTE" log -1 --format='%an <%ae>' gh-pages)" \
    "github-actions[bot] <41898282+github-actions[bot]@users.noreply.github.com>"
  assert_contains "$ERR" "https://eagerminds.github.io/demo-app/"
  # The code branch does not change.
  assert_eq "$(git --git-dir="$REMOTE" rev-parse main)" "$(git rev-parse HEAD)"
}

test_deploy_github_pages_replaces_the_content() {
  _pages_project
  run_cicd deploy github-pages --version 1.0.0
  _site '<h1>v2</h1>' main.js
  run_cicd deploy github-pages --version 1.1.0 --cname docs.eagerminds.tech
  assert_status 0
  assert_eq "$(remote_files)" ".nojekyll CNAME index.html main.js"
  assert_eq "$(remote_show CNAME)" "docs.eagerminds.tech"
  assert_eq "$(remote_log)" "Deploy 1.1.0|Deploy 1.0.0"
  assert_contains "$ERR" "https://docs.eagerminds.tech/"
  run_cicd deploy github-pages --version 1.1.0 --cname docs.eagerminds.tech
  assert_status 0
  assert_contains "$ERR" "already has this content: nothing to deploy"
  assert_eq "$(remote_log)" "Deploy 1.1.0|Deploy 1.0.0"
}

test_deploy_github_pages_prefix_keeps_the_other_sites() {
  _pages_project
  run_cicd deploy github-pages --version 1.0.0 --prefix apis/orders
  assert_status 0
  _site '<h1>invoices</h1>'
  run_cicd deploy github-pages --version 2.0.0 --prefix /apis/invoices/
  assert_status 0
  assert_eq "$(remote_files)" ".nojekyll apis/invoices/index.html apis/orders/_app.js apis/orders/index.html"
  assert_contains "$ERR" "https://eagerminds.github.io/demo-app/apis/invoices/"
  assert_contains "$(git --git-dir="$REMOTE" log -1 --format=%B gh-pages)" "Cicd-Prefix: apis/invoices"
}

test_rollback_github_pages_restores_a_previous_deployment() {
  _pages_project
  run_cicd deploy github-pages --version 1.0.0
  _site '<h1>v2</h1>' main.js
  run_cicd deploy github-pages --version 1.1.0
  run_cicd rollback github-pages
  assert_status 0
  assert_eq "$(remote_log)" "Rollback to 1.0.0|Deploy 1.1.0|Deploy 1.0.0"
  assert_eq "$(remote_files)" ".nojekyll _app.js index.html"
  assert_eq "$(remote_show index.html)" "<h1>v1</h1>"
  run_cicd rollback github-pages --to 1.1.0
  assert_status 0
  assert_eq "$(remote_show index.html)" "<h1>v2</h1>"
  run_cicd rollback github-pages --to 0.9.0
  assert_status 3
  assert_contains "$ERR" "Version 0.9.0 was not deployed to gh-pages"
}

test_rollback_github_pages_of_a_prefix() {
  _pages_project
  run_cicd deploy github-pages --version 1.0.0 --prefix orders
  _site '<h1>invoices</h1>'
  run_cicd deploy github-pages --version 5.0.0 --prefix invoices
  _site '<h1>orders v2</h1>'
  run_cicd deploy github-pages --version 1.1.0 --prefix orders
  run_cicd rollback github-pages --prefix orders
  assert_status 0
  assert_eq "$(remote_show orders/index.html)" "<h1>v1</h1>"
  assert_eq "$(remote_show invoices/index.html)" "<h1>invoices</h1>"
  assert_eq "$(remote_files)" ".nojekyll invoices/index.html orders/_app.js orders/index.html"
}

test_deploy_github_pages_refuses_a_branch_of_the_code() {
  _pages_project
  run_cicd deploy github-pages --version 1.0.0 --branch main
  assert_status 2
  assert_contains "$ERR" "--branch main is a branch of the code"
  run_cicd deploy github-pages --version 1.0.0 --prefix ../x
  assert_status 2
}

test_deploy_github_pages_dry_run_does_not_push() {
  _pages_project
  run_cicd deploy github-pages --version 1.0.0 --dry-run
  assert_status 0
  assert_contains "$ERR" "was not pushed to gh-pages"
  assert_eq "$(git --git-dir="$REMOTE" branch --list gh-pages)" ""
}

test_deploy_github_pages_needs_a_site() {
  _pages_project
  rm -rf .cicd/artifacts/static
  run_cicd deploy github-pages --version 1.0.0
  assert_status 3
  assert_contains "$ERR" "Directory not found for --source / CICD_PAGES_SOURCE: dist"
  mkdir -p "$TEST_TMP/empty-site"
  run_cicd deploy github-pages --version 1.0.0 --source "$TEST_TMP/empty-site"
  assert_status 3
  assert_contains "$ERR" "is empty: run 'cicd package' first"
}
