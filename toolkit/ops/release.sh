# shellcheck shell=bash
# cicd release - final version, release tag and next development version.

usage() {
  cat <<'EOF'
Usage: cicd release [options]

Creates a release following the convention of the technology:

  1. Release version: the current version without its development suffix
     (1.4.0-SNAPSHOT -> 1.4.0). A final version not released yet is released
     as is; otherwise (npm, NuGet, tag-versioned PHP/generic projects) it is
     incremented with --increment.
  2. Sets it in the descriptor, commits "chore(release): 1.4.0" and creates the
     annotated tag v1.4.0 (traceability: build, commit, pipeline URL).
  3. Sets the next development version (1.4.1-SNAPSHOT) when the technology uses
     one (Maven/Gradle by default, any other with CICD_DEV_SUFFIX) and commits it
     with [skip ci].

npm workspaces (the root package.json declares workspaces) release in lockstep:
the version of the root goes to every package of the workspace and to the
ranges between them, and the lockfile follows.
  4. Pushes commits and tag atomically. The tag triggers the workflow that
     builds and publishes the final artifact (on: push: tags: ['v*']).

Run it from a manually triggered workflow (workflow_dispatch) on an allowed
branch, with 'permissions: contents: write' and a checkout with full history.
A tag pushed with GITHUB_TOKEN does not trigger workflows: set CICD_GIT_TOKEN
(a GitHub App token) to push with it, or build and publish in the same run.
Branch protection must allow the identity that pushes.

Options:
  --increment PART        major | minor | patch (default: patch)          [CICD_RELEASE_INCREMENT]
  --release-version V     Explicit release version                        [CICD_RELEASE_VERSION]
  --next-version V        Explicit next development version               [CICD_NEXT_VERSION]
  --next-increment PART   Increment for the next dev version (default: patch) [CICD_NEXT_INCREMENT]
  --dev-suffix SUFFIX     Development suffix, e.g. -SNAPSHOT, -dev; '' to disable [CICD_DEV_SUFFIX]
  --branches REGEX        Branches allowed to release
                          (default: ^(main|master|release/.+|hotfix/.+)$)  [CICD_RELEASE_BRANCHES]
  --tag-prefix PREFIX     Tag prefix (default: v)                         [CICD_TAG_PREFIX]
  --changelog             Require a section of the release version in CHANGELOG.md
                          (## 1.4.0, ## [1.4.0] - 2026-01-31 ...)         [CICD_RELEASE_CHANGELOG]
  --push                  Push commits and tag (default: true)            [CICD_RELEASE_PUSH]
                          Token to push with (default: the checkout's)    [CICD_GIT_TOKEN]
  --tech, --project-dir, --dry-run (prints the plan only), --debug
EOF
}

op_main() {
  cli_init "increment= release-version= next-version= next-increment= dev-suffix= branches= tag-prefix= push changelog" "$@"
  [[ -n "${OPT_TAG_PREFIX+x}" ]] && export CICD_TAG_PREFIX="$OPT_TAG_PREFIX"
  [[ -n "${OPT_DEV_SUFFIX+x}" ]] && export CICD_DEV_SUFFIX="$OPT_DEV_SUFFIX"
  op_begin

  git_require_repo
  tech_detect

  [[ -z "$CTX_TAG" ]] || die_pre "Releases cannot run in tag pipelines."
  [[ -z "$CTX_PR_ID" ]] || die_pre "Releases cannot run in pull request pipelines."

  local branch allowed
  branch="$(git_current_branch)"
  allowed="$(opt branches CICD_RELEASE_BRANCHES '^(main|master|release/.+|hotfix/.+)$')"
  [[ "$branch" =~ $allowed ]] || die_pre "Branch '${branch}' is not allowed to release (allowed: ${allowed})."
  git_require_clean

  local increment next_increment push vsource current release next="" dev_suffix prefix tag latest
  increment="$(opt increment CICD_RELEASE_INCREMENT patch)"
  next_increment="$(opt next-increment CICD_NEXT_INCREMENT patch)"
  validate_enum "--increment" "$increment" "major|minor|patch"
  validate_enum "--next-increment" "$next_increment" "major|minor|patch"
  push="$(opt_bool push CICD_RELEASE_PUSH true)"
  prefix="$(tag_prefix)"
  dev_suffix="$(tech_dev_suffix)"
  [[ -z "$dev_suffix" || "$dev_suffix" =~ ^-[0-9A-Za-z][0-9A-Za-z.-]*$ ]] \
    || die_usage "Invalid --dev-suffix '${dev_suffix}' (expected e.g. -SNAPSHOT or -dev)"

  vsource="$(tech_call version_source)"
  latest="$(latest_release_tag_version)"
  if [[ "$vsource" == descriptor ]]; then
    current="$(tech_call version_get)"
  else
    current="${latest:-}"
  fi

  # 1. Release version
  release="$(opt release-version CICD_RELEASE_VERSION)"
  if [[ -n "$release" ]]; then
    :
  elif [[ -z "$current" ]]; then
    release="${CICD_INITIAL_VERSION:-0.1.0}"
  elif ver_is_prerelease "$current"; then
    release="$(ver_core "$current")"
  elif [[ "$vsource" == descriptor ]] && ! git rev-parse -q --verify "refs/tags/${prefix}${current}" >/dev/null \
      && { [[ -z "$latest" ]] || [[ "$(ver_compare "$current" "$latest")" == 1 ]]; }; then
    # Final version declared in the descriptor and not released yet.
    release="$current"
  else
    release="$(ver_bump "$current" "$increment")"
  fi
  if ! ver_valid "$release" || ! is_final_version "$release"; then
    die_usage "Release version '${release}' must be a final version (N.N.N without suffix)"
  fi
  if [[ -n "$latest" && "$(ver_compare "$release" "$latest")" != 1 ]]; then
    die_pre "Release version ${release} must be greater than the latest release ${latest}."
  fi
  tag="${prefix}${release}"
  if git rev-parse -q --verify "refs/tags/${tag}" >/dev/null || git_remote_tag_exists "$tag"; then
    die_pre "Tag ${tag} already exists."
  fi

  if [[ "$(opt_bool changelog CICD_RELEASE_CHANGELOG false)" == true ]]; then
    _release_require_changelog "$release"
  fi

  # 2. Next development version
  if [[ "$vsource" == descriptor ]]; then
    next="$(opt next-version CICD_NEXT_VERSION)"
    if [[ -z "$next" && -n "$dev_suffix" ]]; then
      next="$(ver_bump "$release" "$next_increment")${dev_suffix}"
    fi
    [[ -z "$next" ]] || ver_valid "$next" || die_usage "Invalid next version '${next}'"
  fi

  local commit_prefix="${CICD_RELEASE_COMMIT_PREFIX:-chore(release):}"
  log_section "Release plan"
  log_info "Technology:        ${CICD_TECH_DETECTED} (version from ${vsource})"
  log_info "Branch:            ${branch}"
  log_info "Current version:   ${current:-<none>}"
  log_info "Release version:   ${release}  (tag ${tag})"
  log_info "Next dev version:  ${next:-<unchanged>}"
  log_info "Push:              ${push}"
  report_set current_version "${current:-}"
  report_set release_version "$release"
  report_set tag "$tag"
  report_set next_version "$next"

  if is_dry_run; then
    log_warn "Dry-run: no files, commits or tags were modified."
    return 0
  fi

  [[ "$push" == true ]] && git_require_up_to_date "$branch"
  git_configure_identity

  # Release commit
  if [[ "$vsource" == descriptor && "$current" != "$release" ]]; then
    tech_call version_set "$release"
    git add -u
    run git commit -q -m "${commit_prefix} ${release}"
  fi
  run git tag -a "$tag" -m "Release ${release}" \
    -m "Build: #${CTX_BUILD_NUMBER} ${CTX_PIPELINE_URL}
Commit: $(git rev-parse HEAD)
Triggered by: ${CTX_ACTOR}"

  # Next development version commit
  if [[ -n "$next" ]]; then
    tech_call version_set "$next"
    git add -u
    run git commit -q -m "${commit_prefix} prepare next development version ${next} [skip ci]"
  fi

  if [[ "$push" == true ]]; then
    local -a refs=("refs/tags/${tag}")
    # Push the branch only when release/next-version commits were created.
    if [[ "$(git rev-parse HEAD)" != "$CTX_COMMIT" ]]; then
      refs=("HEAD:refs/heads/${branch}" "${refs[@]}")
    fi
    git_configure_push_token
    run git push --atomic origin "${refs[@]}"
  else
    log_warn "Push disabled: commits and tag only exist locally."
  fi

  state_write release "RELEASE_VERSION=${release}" "RELEASE_TAG=${tag}" "NEXT_VERSION=${next}"
  log_success "Released ${release} (${tag})"
}

# _release_require_changelog VERSION : CHANGELOG.md of the project has a
# section of VERSION (## 1.4.0, ## [1.4.0], ## v1.4.0 - 2026-01-31 ...).
_release_require_changelog() {
  local version="$1" file=CHANGELOG.md
  [[ -f "$file" ]] || die_pre "--changelog: there is no ${file} in the project."
  local escaped="${version//./\\.}"
  grep -Eq "^##[[:space:]]+\\[?v?${escaped}\\]?([[:space:]]|$)" "$file" \
    || die_pre "--changelog: ${file} has no section of ${version} (e.g. '## ${version}' or '## [${version}] - $(date -u +%Y-%m-%d)')."
  log_info "Changelog:         ${file} has the section of ${version}"
}
