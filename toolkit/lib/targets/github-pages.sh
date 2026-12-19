# shellcheck shell=bash
# Deploy target: GitHub Pages. Publishes a static site (.cicd/artifacts/static
# by default) on the Pages branch of the repository (default gh-pages) with one
# commit per deployment that replaces its content, or only the --prefix folder.
# Pages must publish that branch: Settings > Pages > Build and deployment >
# Source: Deploy from a branch (gh-pages, / (root)).
#
#   - The commit is built with git plumbing (no checkout of the branch) and
#     pushed with the credentials of the checkout (actions/checkout keeps the
#     token of the job: 'permissions: contents: write') or CICD_GIT_TOKEN.
#   - Each commit records the version (trailer Cicd-Version, and Cicd-Prefix):
#     rollback restores the content of a previous deployment with a new commit.
#   - If a concurrent deployment moves the branch, the push is retried
#     (3 attempts); 'concurrency: github-pages' in the workflow avoids it.
#   - Pages sites are public, also for private repositories, except with
#     GitHub Enterprise Cloud (access control of Pages).

readonly _PAGES_REF=refs/cicd/pages

_pages_git_env() {
  export GIT_AUTHOR_NAME="${CICD_GIT_USER_NAME:-github-actions[bot]}"
  export GIT_AUTHOR_EMAIL="${CICD_GIT_USER_EMAIL:-41898282+github-actions[bot]@users.noreply.github.com}"
  export GIT_COMMITTER_NAME="$GIT_AUTHOR_NAME" GIT_COMMITTER_EMAIL="$GIT_AUTHOR_EMAIL"
}

# _pages_fetch DEPTH : the Pages branch of origin in refs/cicd/pages. Returns 1
# when the branch does not exist yet.
_pages_fetch() {
  local rc=0
  git ls-remote --exit-code --heads origin "refs/heads/${PAGES_BRANCH}" >/dev/null 2>&1 || rc=$?
  case "$rc" in
    0) ;;
    2) git update-ref -d "$_PAGES_REF" 2>/dev/null || true; return 1 ;;
    *) die "Cannot read the branch ${PAGES_BRANCH} of origin (git ls-remote, exit ${rc}). The checkout must keep its credentials (actions/checkout) or set CICD_GIT_TOKEN." ;;
  esac
  git fetch --quiet --no-tags --depth="$1" origin "+refs/heads/${PAGES_BRANCH}:${_PAGES_REF}" \
    || die "Cannot fetch the branch ${PAGES_BRANCH} of origin."
}

# _pages_url : address of the site (custom domain, <owner>.github.io/<repo>).
_pages_url() {
  local owner="${CTX_OWNER,,}" repo="${CTX_REPO#*/}" base
  if [[ -n "$PAGES_CNAME" ]]; then base="https://${PAGES_CNAME}"
  elif [[ "${repo,,}" == "${owner}.github.io" ]]; then base="https://${owner}.github.io"
  else base="https://${owner}.github.io/${repo}"
  fi
  printf '%s/%s' "$base" "${PAGES_PREFIX:+${PAGES_PREFIX}/}"
}

# _pages_message FILE SUBJECT VERSION
_pages_message() {
  {
    printf '%s\n\n' "$2"
    printf 'Cicd-Version: %s\n' "$3"
    [[ -n "$PAGES_PREFIX" ]] && printf 'Cicd-Prefix: %s\n' "$PAGES_PREFIX"
    [[ -n "$CTX_COMMIT" ]] && printf 'Cicd-Commit: %s\n' "$CTX_COMMIT"
    [[ -n "$CTX_PIPELINE_URL" ]] && printf 'Cicd-Pipeline: %s\n' "$CTX_PIPELINE_URL"
  } > "$1"
}

# _pages_push COMMIT : fast-forward of the Pages branch to COMMIT. Returns 1
# when the branch moved meanwhile (the caller retries); other errors die.
_pages_push() {
  local commit="$1" out rc=0
  out="$(tmp_file)"
  if is_dry_run; then
    log_warn "Dry-run: ${commit:0:7} was not pushed to ${PAGES_BRANCH}."
    return 0
  fi
  log_cmd git push origin "${commit}:refs/heads/${PAGES_BRANCH}"
  git push --quiet origin "${commit}:refs/heads/${PAGES_BRANCH}" > "$out" 2>&1 || rc=$?
  (( rc == 0 )) && return 0
  if grep -qiE 'non-fast-forward|fetch first|\[rejected\]|stale info|cannot lock ref' "$out"; then
    return 1
  fi
  log_error "$(redact "$(cat "$out")")"
  die "Cannot push to the branch ${PAGES_BRANCH}. The job needs 'permissions: contents: write' (with the credentials of actions/checkout) or CICD_GIT_TOKEN."
}

# _pages_commit BUILD_FN SUBJECT VERSION : commit on top of the Pages branch
# with the tree that BUILD_FN writes in the index GIT_INDEX_FILE (args: the
# base commit, empty for a new branch), then push. Retries when the branch
# moves. Sets PAGES_COMMIT ("" when nothing changed).
_pages_commit() {
  local build="$1" subject="$2" version="$3" attempt base tree msg
  _pages_git_env
  git_configure_push_token
  msg="$(tmp_file)"
  _pages_message "$msg" "$subject" "$version"
  for attempt in 1 2 3; do
    base=""
    _pages_fetch 1 && base="$(git rev-parse "${_PAGES_REF}^{commit}")"
    GIT_INDEX_FILE="$(tmp_dir)/index"
    export GIT_INDEX_FILE
    "$build" "$base"
    tree="$(git write-tree)"
    unset GIT_INDEX_FILE
    if [[ -n "$base" && "$tree" == "$(git rev-parse "${base}^{tree}")" ]]; then
      log_success "The branch ${PAGES_BRANCH} already has this content: nothing to deploy."
      PAGES_COMMIT=""
      return 0
    fi
    local -a parent=()
    [[ -n "$base" ]] && parent=(-p "$base")
    PAGES_COMMIT="$(git commit-tree "$tree" "${parent[@]}" -F "$msg")"
    if _pages_push "$PAGES_COMMIT"; then return 0; fi
    log_warn "The branch ${PAGES_BRANCH} moved meanwhile: retrying (${attempt}/3)"
  done
  die "Cannot update the branch ${PAGES_BRANCH} after 3 attempts: other deployments keep moving it (use 'concurrency: github-pages' in the workflow)."
}

# _pages_tree_site BASE : the index with the site (PAGES_SOURCE) in the root or
# in PAGES_PREFIX (keeping the rest of BASE), .nojekyll and CNAME.
_pages_tree_site() {
  local base="$1" stage dest
  stage="$(tmp_dir)"
  dest="$stage${PAGES_PREFIX:+/$PAGES_PREFIX}"
  mkdir -p "$dest"
  (cd "$PAGES_SOURCE" && tar --exclude=.git -cf - .) | (cd "$dest" && tar -xf -)
  # Files starting with _ are served without Jekyll.
  : > "$stage/.nojekyll"
  [[ -n "$PAGES_CNAME" ]] && printf '%s\n' "$PAGES_CNAME" > "$stage/CNAME"
  local -a paths=(.)
  if [[ -n "$base" && -n "$PAGES_PREFIX" ]]; then
    git read-tree "$base"
    paths=("$PAGES_PREFIX" .nojekyll)
    [[ -n "$PAGES_CNAME" ]] && paths+=(CNAME)
  else
    git read-tree --empty
  fi
  git -C "$stage" --git-dir="$PAGES_GIT_DIR" --work-tree="$stage" add --all --force -- "${paths[@]}"
}

# _pages_init : the repository of the checkout, from its top directory.
_pages_init() {
  git_require_repo
  PAGES_GIT_DIR="$(git rev-parse --absolute-git-dir)"
  cd "$(git rev-parse --show-toplevel)" || die "Cannot enter the top directory of the repository."
}

github_pages_deploy() {
  validate_dir "--source / CICD_PAGES_SOURCE" "$PAGES_SOURCE"
  [[ -n "$(find "$PAGES_SOURCE" -mindepth 1 -print -quit)" ]] || die_pre "The site ${PAGES_SOURCE} is empty: run 'cicd package' first."
  [[ -f "$PAGES_SOURCE/index.html" ]] || log_warn "${PAGES_SOURCE} has no index.html."
  PAGES_SOURCE="$(cd "$PAGES_SOURCE" && pwd)"
  _pages_init
  log_info "GitHub Pages: branch ${PAGES_BRANCH}${PAGES_PREFIX:+, folder ${PAGES_PREFIX}}"
  _pages_commit _pages_tree_site "Deploy ${DEPLOY_VERSION}${PAGES_PREFIX:+ to ${PAGES_PREFIX}}" "$DEPLOY_VERSION"
  _pages_report
}

# _pages_deployments : "commit<TAB>version" of the deployments of PAGES_PREFIX
# in the fetched history, newest first.
_pages_deployments() {
  git log --format='%H%x09%(trailers:key=Cicd-Version,valueonly,separator=%x2C)%x09%(trailers:key=Cicd-Prefix,valueonly,separator=%x2C)' "$_PAGES_REF" \
    | awk -F'\t' -v p="$PAGES_PREFIX" '$2 != "" && $3 == p {print $1 "\t" $2}'
}

github_pages_rollback() {
  _pages_init
  _pages_fetch 200 || die_pre "The branch ${PAGES_BRANCH} does not exist: there is nothing to roll back."
  local list current target commit
  list="$(tmp_file)"
  _pages_deployments > "$list"
  current="$(head -n1 "$list" | cut -f2)"
  [[ -n "$current" ]] || die_pre "No deployments of cicd in the branch ${PAGES_BRANCH}${PAGES_PREFIX:+ (folder ${PAGES_PREFIX})}."
  if [[ -n "$ROLLBACK_TO" ]]; then
    target="$ROLLBACK_TO"
    commit="$(awk -F'\t' -v v="$target" '$2 == v {print $1; exit}' "$list")"
    [[ -n "$commit" ]] || die_pre "Version ${target} was not deployed to ${PAGES_BRANCH}${PAGES_PREFIX:+ (folder ${PAGES_PREFIX})} in its last 200 commits."
  else
    IFS=$'\t' read -r commit target < <(awk -F'\t' -v v="$current" '$2 != v {print; exit}' "$list") || true
    [[ -n "${commit:-}" ]] || die_pre "No previous deployment different from ${current} in the branch ${PAGES_BRANCH}."
  fi
  log_info "Restoring ${target} (${commit:0:7}) over ${current}"
  PAGES_ROLLBACK_COMMIT="$commit"
  DEPLOY_VERSION="$target"
  _pages_commit _pages_tree_rollback "Rollback to ${target}${PAGES_PREFIX:+ in ${PAGES_PREFIX}}" "$target"
  report_set rolled_back_to "$target"
  _pages_report
}

# _pages_tree_rollback BASE : the index with the content of the deployment
# PAGES_ROLLBACK_COMMIT (its folder PAGES_PREFIX, keeping the rest of BASE).
_pages_tree_rollback() {
  local base="$1"
  if [[ -n "$PAGES_PREFIX" ]]; then
    git read-tree "$base"
    git rm -r --cached --quiet --ignore-unmatch -- ":(top)${PAGES_PREFIX}"
    git read-tree --prefix="${PAGES_PREFIX}/" "${PAGES_ROLLBACK_COMMIT}:${PAGES_PREFIX}"
  else
    git read-tree "$PAGES_ROLLBACK_COMMIT"
  fi
}

_pages_report() {
  local url
  url="$(_pages_url)"
  report_set branch "$PAGES_BRANCH"
  report_set commit "${PAGES_COMMIT:-}"
  report_set url "$url"
  [[ -n "${PAGES_COMMIT:-}" ]] && log_success "Deployed ${DEPLOY_VERSION} to the branch ${PAGES_BRANCH} (${PAGES_COMMIT:0:7}): ${url}"
  provider_call summary "- GitHub Pages: ${url} (${DEPLOY_VERSION})"
}
