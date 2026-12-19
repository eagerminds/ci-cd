# shellcheck shell=bash
# cicd publish - publish artifacts to a registry/repository.

usage() {
  cat <<'EOF'
Usage: cicd publish [github|npmjs|codeartifact|s3|ghcr|ecr] [options]

Without a target (or with auto), the destination of the ecosystem of the project:
  CICD_PUBLISH_MAVEN (Maven, Gradle), CICD_PUBLISH_NPM, CICD_PUBLISH_NUGET,
  CICD_PUBLISH_COMPOSER, CICD_PUBLISH_PYTHON, CICD_PUBLISH_SWIFT, CICD_PUBLISH_GENERIC
  (make, generic): a target and its options, e.g. "codeartifact" or
  "s3 --destination s3://bucket/php --composer-url https://php.example.com", or none.
  Default: github for Maven, npm and NuGet (GitHub Packages); the rest are not published.
  Private npm packages (an application, a frontend) are not published; at the root
  of a workspace, its packages that are not private are.
  The options given here go after the ones of the variable.

Release builds (tag pipelines) publish final versions; other builds publish
unique pre-release/snapshot versions. Publishing from pull request pipelines
is blocked unless CICD_PUBLISH_ALLOW_PR=true.

cicd publish github         Publish to GitHub. Libraries with a GitHub Packages registry go there
                            with their native tool (Maven/Gradle: maven.pkg.github.com/<owner>/<repo>;
                            npm: npm.pkg.github.com, the package must be @<owner>/...;
                            .NET: nuget.pkg.github.com/<owner>); token with packages: write.
                            The rest (Swift, Python, PHP, make, generic) upload their artifacts
                            to the GitHub Release of the tag, created when missing (tag pipelines
                            only); token with contents: write.
                            Token in CICD_GITHUB_PACKAGES_TOKEN or GITHUB_TOKEN.
  --owner NAME              Owner of the packages (default: owner of the repository) [CICD_GITHUB_OWNER]
  --repository OWNER/NAME   Maven repository / repository of the release
                            (default: the repository built)            [CICD_GITHUB_REPOSITORY]
  --args "ARGS"             Extra arguments for the publish tool       [CICD_PUBLISH_ARGS]
  --release                 GitHub Release even if the technology has a registry
                            (e.g. the jar of a Java application)       [CICD_GITHUB_RELEASE]
  --draft                   Leave the release as a draft for review    [CICD_GITHUB_RELEASE_DRAFT]
  --file PATH               Release: file/directory to upload (repeatable,
                            default: .cicd/artifacts/*; directories as zip)

cicd publish npmjs          npm publish to registry.npmjs.org with NPM_TOKEN
  --access LEVEL            public | restricted (default: public)      [CICD_NPM_ACCESS]
  --provenance              Signed provenance statement (needs an OIDC token:
                            'permissions: id-token: write'; default: false) [CICD_NPM_PROVENANCE]
  --sbom                    CycloneDX SBOM of the runtime dependencies in
                            .cicd/artifacts/ (any npm target)          [CICD_NPM_SBOM]
  --args "ARGS"             Extra arguments for npm publish            [CICD_PUBLISH_ARGS]

npm: development versions get the dist-tag dev, pre-releases of a tag (1.2.0-rc.1)
next, and a hotfix of an older line release-<major>.<minor>; latest only moves to
the highest release. A version that is already in the registry is skipped.

cicd publish ghcr           Push the image built by 'cicd package docker' to ghcr.io
                            (token with packages: write in CICD_GITHUB_PACKAGES_TOKEN or GITHUB_TOKEN)
  --repository OWNER/NAME   Image repository (default: owner/slug of the repository) [CICD_GHCR_REPOSITORY]
  --tag TAG                 Extra tag to push (repeatable)             [CICD_GHCR_EXTRA_TAGS]

AWS targets require CICD_AWS_ROLE_ARN + CICD_AWS_REGION and an OIDC token
('permissions: id-token: write').

cicd publish ecr            Push the image built by 'cicd package docker'
  --repository NAME         ECR repository (default: repository slug)  [CICD_ECR_REPOSITORY]
  --registry HOST           Registry (default: <account>.dkr.ecr.<region>.amazonaws.com) [CICD_ECR_REGISTRY]
  --tag TAG                 Extra tag to push (repeatable)             [CICD_ECR_EXTRA_TAGS]

cicd publish codeartifact   Publish the library/package with its native tool
                            (maven deploy, gradle publish, npm publish, dotnet nuget push,
                            twine upload, SwiftPM: Swift registry; PHP/make/generic: generic
                            package with the artifact)
  --repository NAME         CodeArtifact repository                    [CICD_CODEARTIFACT_PUBLISH_REPOSITORY,
                                                                        CICD_CODEARTIFACT_REPOSITORY]
  --args "ARGS"             Extra arguments for the publish tool       [CICD_PUBLISH_ARGS]
  Requires CICD_CODEARTIFACT_DOMAIN (and CICD_CODEARTIFACT_DOMAIN_OWNER for cross-account).

cicd publish s3             Upload artifacts to an S3 artifact store under <destination>/<version>/
  --destination S3_URI      e.g. s3://my-artifacts/my-app              [CICD_S3_ARTIFACTS_URI]
  --file PATH               File/directory to upload (repeatable, default: .cicd/artifacts/*)
  --flat                    Do not add the /<version>/ prefix          [CICD_S3_FLAT]
  --composer-url URL        PHP libraries: Composer repository stored in <destination> and
                            served at URL (dist/<vendor>/<package>/<version>.zip and
                            packages.json; development builds share X.Y.Z-dev)
                                                                       [CICD_COMPOSER_REPOSITORY_URL]

Common: --tech, --project-dir, --dry-run, --debug
EOF
}

op_main() {
  local target="${1:-}"
  case "$target" in
    -h|--help) usage; exit 0 ;;
    ""|-*) _publish_auto "$@"; return ;;
    auto) shift; _publish_auto "$@"; return ;;
  esac
  shift
  PUBLISH_EXTRA_ARGS=()

  case "$target" in
    ecr)
      cli_init "repository= registry= tag+" "$@"
      op_begin ecr
      _publish_guard
      tech_detect
      version_resolve
      local repository registry extra
      repository="$(opt repository CICD_ECR_REPOSITORY "$CTX_REPO_SLUG")"
      validate_regex "--repository / CICD_ECR_REPOSITORY" "$repository" '^[a-z0-9]+([._/-][a-z0-9]+)*$' 'a lowercase ECR repository name'
      registry="$(opt registry CICD_ECR_REGISTRY)"
      extra="$(opt_list tag CICD_ECR_EXTRA_TAGS | tr '\n' ' ')"
      ecr_publish "$repository" "$registry" "$extra"
      ;;
    codeartifact)
      cli_init "repository= args=" "$@"
      op_begin codeartifact
      _publish_guard
      local repo
      repo="$(opt repository CICD_CODEARTIFACT_PUBLISH_REPOSITORY "${CICD_CODEARTIFACT_REPOSITORY:-}")"
      require_value "--repository / CICD_CODEARTIFACT_PUBLISH_REPOSITORY" "$repo"
      validate_name "--repository" "$repo"
      require_value "CICD_CODEARTIFACT_DOMAIN" "${CICD_CODEARTIFACT_DOMAIN:-}"
      mapfile -t PUBLISH_EXTRA_ARGS < <(split_args "$(opt args CICD_PUBLISH_ARGS)")
      tech_detect
      version_resolve
      report_set technology "$CICD_TECH_DETECTED"
      report_set repository "$repo"
      log_info "Technology: ${CICD_TECH_DETECTED} | repository: ${CICD_CODEARTIFACT_DOMAIN}/${repo}"
      tech_call publish_codeartifact "$repo"
      ;;
    github)
      cli_init "owner= repository= args= release draft file+" "$@"
      [[ -n "${OPT_OWNER:-}" ]] && export CICD_GITHUB_OWNER="$OPT_OWNER"
      [[ -n "${OPT_REPOSITORY:-}" ]] && export CICD_GITHUB_REPOSITORY="$OPT_REPOSITORY"
      op_begin github
      _publish_guard
      github_packages_params
      mapfile -t PUBLISH_EXTRA_ARGS < <(split_args "$(opt args CICD_PUBLISH_ARGS)")
      tech_detect
      version_resolve
      report_set technology "$CICD_TECH_DETECTED"
      # Like codeartifact: the technology decides the format. Without a
      # GitHub Packages registry, its artifacts go to the GitHub Release.
      if [[ "$(opt_bool release CICD_GITHUB_RELEASE false)" == true ]] || ! tech_supports publish_github; then
        local draft
        draft="$(opt_bool draft CICD_GITHUB_RELEASE_DRAFT false)"
        report_set destination release
        log_info "Technology: ${CICD_TECH_DETECTED} | GitHub Release of ${GITHUB_PACKAGES_REPO}"
        github_release_require_tag
        local -a assets=()
        _publish_files assets
        github_release_publish "$draft" "${assets[@]}"
      else
        report_set destination packages
        report_set owner "$GITHUB_PACKAGES_OWNER"
        log_info "Technology: ${CICD_TECH_DETECTED} | GitHub Packages of ${GITHUB_PACKAGES_OWNER}"
        tech_call publish_github
      fi
      ;;
    npmjs)
      cli_init "access= provenance sbom args=" "$@"
      op_begin npmjs
      _publish_guard
      require_value "NPM_TOKEN (automation or granular token of npmjs.com)" "${NPM_TOKEN:-}"
      mask "$NPM_TOKEN"
      NPMJS_ACCESS="$(opt access CICD_NPM_ACCESS public)"
      validate_enum "--access / CICD_NPM_ACCESS" "$NPMJS_ACCESS" "public|restricted"
      NPMJS_PROVENANCE="$(opt_bool provenance CICD_NPM_PROVENANCE false)"
      NPM_SBOM="$(opt_bool sbom CICD_NPM_SBOM false)"
      mapfile -t PUBLISH_EXTRA_ARGS < <(split_args "$(opt args CICD_PUBLISH_ARGS)")
      tech_detect
      version_resolve
      report_set access "$NPMJS_ACCESS"
      tech_call publish_npmjs
      ;;
    ghcr)
      cli_init "repository= tag+" "$@"
      op_begin ghcr
      _publish_guard
      tech_detect
      version_resolve
      local ghcr_repository ghcr_extra
      ghcr_repository="$(opt repository CICD_GHCR_REPOSITORY "${CTX_OWNER:+${CTX_OWNER}/}${CTX_REPO_SLUG}")"
      ghcr_repository="${ghcr_repository,,}"
      validate_regex "--repository / CICD_GHCR_REPOSITORY" "$ghcr_repository" '^[a-z0-9-]+/[a-z0-9]+([._/-][a-z0-9]+)*$' 'owner/name of a GHCR image (lower case)'
      ghcr_extra="$(opt_list tag CICD_GHCR_EXTRA_TAGS | tr '\n' ' ')"
      ghcr_publish "$ghcr_repository" "$ghcr_extra"
      ;;
    s3)
      cli_init "destination= file+ flat composer-url=" "$@"
      op_begin s3
      _publish_guard
      tech_detect
      version_resolve
      local destination flat composer_url
      destination="$(opt destination CICD_S3_ARTIFACTS_URI)"
      require_value "--destination / CICD_S3_ARTIFACTS_URI" "$destination"
      validate_s3_uri "--destination" "$destination"
      composer_url="$(opt composer-url CICD_COMPOSER_REPOSITORY_URL)"
      if [[ -n "$composer_url" ]]; then
        validate_regex "--composer-url / CICD_COMPOSER_REPOSITORY_URL" "$composer_url" '^https?://[^[:space:]]+$' 'an http(s) URL'
        tech_supports publish_composer || die_usage "--composer-url publishes PHP libraries (detected technology: ${CICD_TECH_DETECTED})."
        tech_call publish_composer "$destination" "$composer_url"
        return 0
      fi
      flat="$(opt_bool flat CICD_S3_FLAT false)"
      local -a files=()
      _publish_files files
      s3_artifact_publish "$destination" "$flat" "${files[@]}"
      ;;
    *) die_usage "Unknown publish target '${target}' (allowed: github, npmjs, codeartifact, s3, ghcr, ecr)" ;;
  esac
}

# _publish_auto [OPTIONS...] : publish to the destination of the ecosystem of
# the project (CICD_PUBLISH_<ECOSYSTEM>), with OPTIONS after its own.
_publish_auto() {
  local -a args=("$@")
  local i
  # --tech and --project-dir select the project before the target is known.
  for ((i = 0; i < ${#args[@]}; i++)); do
    case "${args[i]}" in
      --project-dir|-C) export CICD_PROJECT_DIR="${args[i + 1]:-}" ;;
      --project-dir=*) export CICD_PROJECT_DIR="${args[i]#*=}" ;;
      --tech) export CICD_TECH="${args[i + 1]:-}" ;;
      --tech=*) export CICD_TECH="${args[i]#*=}" ;;
    esac
  done
  local tech private=false
  tech="$(cd "${CICD_PROJECT_DIR:-.}" 2>/dev/null && tech_detect && printf '%s' "$CICD_TECH_DETECTED")" \
    || die_pre "Cannot enter project directory: ${CICD_PROJECT_DIR:-.}"
  local ecosystem default=""
  case "$tech" in
    maven|gradle) ecosystem=MAVEN default=github ;;
    node) ecosystem=NPM default=github ;;
    dotnet) ecosystem=NUGET default=github ;;
    php) ecosystem=COMPOSER ;;
    python) ecosystem=PYTHON ;;
    swift) ecosystem=SWIFT ;;
    *) ecosystem=GENERIC ;;
  esac
  local var="CICD_PUBLISH_${ecosystem}"
  local value="${!var:-$default}"
  # The root of a workspace is private, but publishes its packages.
  if [[ "$tech" == node ]] \
      && jq -e '.private == true and .workspaces == null' "${CICD_PROJECT_DIR:-.}/package.json" >/dev/null 2>&1 \
      && [[ ! -f "${CICD_PROJECT_DIR:-.}/pnpm-workspace.yaml" ]]; then
    private=true
  fi
  if [[ -z "$value" || "$value" == none || "$private" == true ]]; then
    CICD_TARGET=none
    if [[ "$private" == true ]]; then
      log_info "Not published: private npm package (an application or a frontend: deploy it instead)."
    elif [[ -z "$value" ]]; then
      log_info "Not published: no destination for ${tech} (set ${var}, e.g. codeartifact, github or s3 ...)."
    else
      log_info "Not published (${var}=none)."
    fi
    report_set skipped "no destination"
    return 0
  fi
  local -a words=()
  mapfile -t words < <(split_args "$value")
  case "${words[0]}" in
    github|npmjs|codeartifact|s3|ghcr|ecr) ;;
    *) die_usage "Invalid ${var} '${value}': the first word must be a target (github, npmjs, codeartifact, s3, ghcr, ecr) or none." ;;
  esac
  local source="$var"
  [[ -n "${!var:-}" ]] || source="default"
  log_info "Destination of ${tech}: ${value} (${source})"
  op_main "${words[@]}" "${args[@]}"
}

# _publish_files ARRAY : the --file options, or every artifact of 'cicd package'.
_publish_files() {
  local -n _files="$1"
  mapfile -t _files < <(opt_list file)
  if ((${#_files[@]} == 0)); then
    [[ -d "$CICD_ARTIFACTS_DIR" ]] || die_pre "No artifacts in ${CICD_ARTIFACTS_DIR}. Run 'cicd package' first or pass --file."
    mapfile -t _files < <(find "$CICD_ARTIFACTS_DIR" -mindepth 1 -maxdepth 1 ! -name MANIFEST | sort)
  fi
  return 0
}

_publish_guard() {
  if [[ -n "$CTX_PR_ID" ]] && ! is_true "${CICD_PUBLISH_ALLOW_PR:-false}"; then
    die_pre "Publishing from pull request pipelines is disabled (set CICD_PUBLISH_ALLOW_PR=true to allow it)."
  fi
}
