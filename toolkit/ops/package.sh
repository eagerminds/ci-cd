# shellcheck shell=bash
# cicd package - build the deliverable artifact.

usage() {
  cat <<'EOF'
Usage: cicd package [docker|zip] [options]

Builds the artifact and stores it in .cicd/artifacts/ (MANIFEST with sha256).
Share it between steps with:   artifacts: [ .cicd/** ]

cicd package            Native artifact of the technology
  maven/gradle  JAR/WAR                    node    static site (.cicd/artifacts/static) or npm tgz
  dotnet        publish zip or NuGet       php     application zip (composer --no-dev)
  python        wheel + sdist (library: pyproject with [build-system]) or application zip
                with the runtime dependencies (app: e.g. AWS Lambda); --args go to pip
  swift         Xcode: archive, zip of the .app and of the dSYMs (MARKETING_VERSION and
                CURRENT_PROJECT_VERSION stamped); SwiftPM: zip of the release executables
  make          files of 'make package' (CICD_MAKE_ARTIFACTS, default dist/*), else as generic
  generic       zip, or static site when the source has an index.html
  Options:
    --kind KIND        auto | app | library | static (node, dotnet, python, generic) [CICD_PACKAGE_KIND]
    --args "ARGS"      Extra arguments for the build tool                   [CICD_PACKAGE_ARGS]
    --command "CMD"    Replace the default packaging                        [CICD_PACKAGE_COMMAND]

cicd package docker     Docker image (needs the Docker socket; the cicd action mounts it)
  Options:
    --name NAME        Local image name (default: repository slug)          [CICD_IMAGE_NAME]
    --dockerfile FILE  Dockerfile (default: Dockerfile)                     [CICD_DOCKERFILE]
    --context DIR      Build context (default: .)                           [CICD_DOCKER_CONTEXT]
    --build-arg K=V    Build argument (repeatable)                          [CICD_DOCKER_BUILD_ARGS]
    --target STAGE     Multi-stage target                                   [CICD_DOCKER_TARGET]
    --platform P       Target platform, e.g. linux/amd64                    [CICD_DOCKER_PLATFORM]
    --tag TAG          Additional tag (repeatable)                          [CICD_IMAGE_EXTRA_TAGS]
    --channel MODE     Moving channel tag: auto or none (default: auto)     [CICD_IMAGE_CHANNEL]
    --save             Save the image to .cicd/image.tar for later steps    [CICD_DOCKER_SAVE]
    --ecr-login        Log in to ECR first (private base images)            [CICD_DOCKER_ECR_LOGIN]
    --static           Image of a static site without a Dockerfile: unprivileged nginx
                       (port 8080, /health), as the corporate chart expects  [CICD_DOCKER_STATIC]
    --source DIR       Site of --static (default: .cicd/artifacts/static or dist) [CICD_DOCKER_STATIC_SOURCE]
    --spa              --static: unknown paths serve index.html (single-page apps) [CICD_DOCKER_STATIC_SPA]
                       Base image: CICD_DOCKER_STATIC_BASE_IMAGE (default: pinned nginx-unprivileged)
  Tags: <artifact-version> and sha-<commit>. Build arg APP_VERSION is always set.
  Channel (auto, in CI): latest in release builds (unless an older line is
  hotfixed), dev in builds of the default branch; none in pull requests and
  other branches. Deploys always use the version tag, never the channel.
  OCI labels: revision, source, version, created, build number, pipeline URL.

cicd package zip        Zip bundle (e.g. CodeDeploy bundle with appspec.yml)
  Options:
    --source DIR       Directory to zip (default: .)                        [CICD_PACKAGE_SOURCE]
    --include GLOB     Only include these paths (repeatable)                [CICD_PACKAGE_INCLUDES]
    --exclude GLOB     Exclude paths (repeatable)                           [CICD_PACKAGE_EXCLUDES]
    --name NAME        Bundle name (default: repository slug)               [CICD_PACKAGE_NAME]

Common: --tech, --project-dir, --dry-run, --debug
EOF
}

op_main() {
  local sub=""
  if [[ "${1:-}" == docker || "${1:-}" == zip ]]; then sub="$1"; shift; fi
  case "$sub" in
    docker)
      cli_init "name= dockerfile= context= build-arg+ target= platform= tag+ channel= save ecr-login static source= spa" "$@"
      op_begin docker
      _package_docker
      ;;
    zip)
      cli_init "source= include+ exclude+ name=" "$@"
      op_begin zip
      _package_zip
      ;;
    *)
      cli_init "kind= args= command=" "$@"
      op_begin
      PACKAGE_KIND="$(opt kind CICD_PACKAGE_KIND auto)"
      validate_enum "--kind / CICD_PACKAGE_KIND" "$PACKAGE_KIND" "auto|app|library|static"
      export PACKAGE_KIND
      tech_detect
      version_resolve
      log_info "Artifact version: ${CICD_ARTIFACT_VERSION}"
      report_set version "$CICD_ARTIFACT_VERSION"
      tech_op package
      ;;
  esac
}

_package_docker() {
  docker_require
  tech_detect
  version_resolve

  local name dockerfile context target platform
  name="$(opt name CICD_IMAGE_NAME "$CTX_REPO_SLUG")"
  name="${name,,}"
  validate_regex "--name / CICD_IMAGE_NAME" "$name" '^[a-z0-9]+([._/-][a-z0-9]+)*$' 'a lowercase image name'
  target="$(opt target CICD_DOCKER_TARGET)"
  platform="$(opt platform CICD_DOCKER_PLATFORM)"
  if [[ "$(opt_bool static CICD_DOCKER_STATIC false)" == true ]]; then
    context="$(_package_docker_static)"
    dockerfile="$context/Dockerfile"
  else
    dockerfile="$(opt dockerfile CICD_DOCKERFILE Dockerfile)"
    context="$(opt context CICD_DOCKER_CONTEXT .)"
    validate_file "--dockerfile" "$dockerfile"
    validate_dir "--context" "$context"
  fi

  local -a tags=("$CICD_ARTIFACT_VERSION" "sha-${CTX_SHORT_SHA}") channels=()
  local t
  while IFS= read -r t; do [[ -n "$t" ]] && tags+=("$t"); done < <(opt_list tag CICD_IMAGE_EXTRA_TAGS)
  t="$(_package_docker_channel)"
  [[ -n "$t" ]] && channels+=("$t")

  local -a args=(build --file "$dockerfile")
  for t in "${tags[@]}" "${channels[@]}"; do
    validate_regex "image tag" "$t" '^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$' 'a valid Docker tag'
    args+=(--tag "${name}:${t}")
  done
  args+=(
    --label "org.opencontainers.image.revision=${CTX_COMMIT}"
    --label "org.opencontainers.image.version=${CICD_ARTIFACT_VERSION}"
    --label "org.opencontainers.image.created=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    --label "org.opencontainers.image.title=${name}"
    --label "tech.eagerminds.cicd.build-number=${CTX_BUILD_NUMBER}"
    --label "tech.eagerminds.cicd.pipeline-url=${CTX_PIPELINE_URL}"
    --label "tech.eagerminds.cicd.toolkit-version=${CICD_VERSION_TOOLKIT}"
    --build-arg "APP_VERSION=${CICD_ARTIFACT_VERSION}"
  )
  [[ -n "$CTX_REPO_URL" ]] && args+=(--label "org.opencontainers.image.source=${CTX_REPO_URL}")
  local ba
  while IFS= read -r ba; do
    [[ -z "$ba" ]] && continue
    [[ "$ba" == *=* ]] || die_usage "Invalid --build-arg '${ba}' (expected KEY=VALUE)"
    args+=(--build-arg "$ba")
  done < <(opt_list build-arg CICD_DOCKER_BUILD_ARGS)
  [[ -n "$target" ]] && args+=(--target "$target")
  [[ -n "$platform" ]] && args+=(--platform "$platform")
  args+=("$context")

  if [[ "$(opt_bool ecr-login CICD_DOCKER_ECR_LOGIN false)" == true ]]; then
    aws_auth
    ecr_login
  fi

  DOCKER_BUILDKIT=1 run docker "${args[@]}"

  local archive=""
  if [[ "$(opt_bool save CICD_DOCKER_SAVE false)" == true ]]; then
    archive="$CICD_STATE_DIR/image.tar"
    mkdir -p "$CICD_STATE_DIR"
    run docker save -o "$archive" "${name}:${tags[0]}"
  fi
  state_write image "IMAGE_NAME=${name}" "IMAGE_TAGS=${tags[*]}" "IMAGE_CHANNELS=${channels[*]}" "IMAGE_ARCHIVE=${archive}"
  report_set image "${name}:${tags[0]}"
  report_set tags "${tags[*]}"
  report_set channel "${channels[*]}"
  log_success "Image built: ${name}:${tags[0]}"
}

# Base image of 'package docker --static': nginx without root (uid 101), port
# 8080. Pinned by digest; Renovate/Dependabot can bump it.
readonly STATIC_BASE_IMAGE="nginxinc/nginx-unprivileged:1.30.6-alpine@sha256:f5116ed4606f3eb015dd4a8e28cb9b351476dc0ad4bc6e9f93b19cec130cdf03"

# _package_docker_static : prints a build context with the site, a Dockerfile
# and the nginx configuration (port 8080, /health, cache headers).
_package_docker_static() {
  local source default_source=dist base spa fallback="=404" ctx
  [[ -d "$CICD_ARTIFACTS_DIR/static" ]] && default_source="$(relpath "$CICD_ARTIFACTS_DIR/static")"
  source="$(opt source CICD_DOCKER_STATIC_SOURCE "$default_source")"
  validate_dir "--source / CICD_DOCKER_STATIC_SOURCE" "$source"
  [[ -f "$source/index.html" ]] || log_warn "${source} has no index.html."
  base="${CICD_DOCKER_STATIC_BASE_IMAGE:-$STATIC_BASE_IMAGE}"
  validate_regex "CICD_DOCKER_STATIC_BASE_IMAGE" "$base" '^[a-z0-9.-]+(:[0-9]+)?(/[a-z0-9._-]+)+(:[A-Za-z0-9._-]+)?(@sha256:[a-f0-9]{64})?$' 'an image reference'
  spa="$(opt_bool spa CICD_DOCKER_STATIC_SPA false)"
  [[ "$spa" == true ]] && fallback="/index.html"
  ctx="$(tmp_dir)"
  mkdir -p "$ctx/site"
  (cd "$source" && tar --exclude=.git -cf - .) | (cd "$ctx/site" && tar -xf -)
  # nginx runs as uid 101: every file must be readable.
  chmod -R u+rwX,go+rX "$ctx/site"
  cat > "$ctx/Dockerfile" <<EOF
# Generated by 'cicd package docker --static': the static site served by nginx
# without root privileges on port 8080 (health check: /health).
FROM ${base}
COPY nginx.conf /etc/nginx/conf.d/default.conf
COPY site/ /usr/share/nginx/html/
EXPOSE 8080
EOF
  cat > "$ctx/nginx.conf" <<EOF
# Generated by 'cicd package docker --static'.
map \$uri \$cicd_cache_control {
    default "no-cache";
    "~*\\.(?:css|js|mjs|map|png|jpe?g|gif|svg|ico|webp|avif|woff2?|ttf)\$" "public, max-age=3600";
}

server {
    listen 8080;
    listen [::]:8080;
    server_name _;
    root /usr/share/nginx/html;
    index index.html;
    server_tokens off;
    absolute_redirect off;

    add_header Cache-Control \$cicd_cache_control always;
    add_header X-Content-Type-Options "nosniff" always;
    add_header Referrer-Policy "no-referrer" always;

    location = /health {
        access_log off;
        default_type text/plain;
        return 200 "ok";
    }

    location ~* \\.ya?ml\$ {
        default_type application/yaml;
        try_files \$uri =404;
    }

    location / {
        try_files \$uri \$uri/ ${fallback};
    }
}
EOF
  log_info "Static site ${source} on ${base%%@*} (port 8080, /health$([[ "$spa" == true ]] && echo ', single-page app'))"
  printf '%s' "$ctx"
}

# _package_docker_channel : moving tag of this build (--channel auto, in CI):
# latest in release builds of the highest version, dev in builds of the
# default branch (main or master when unknown); nothing otherwise.
_package_docker_channel() {
  local mode
  mode="$(opt channel CICD_IMAGE_CHANNEL auto)"
  validate_enum "--channel / CICD_IMAGE_CHANNEL" "$mode" "auto|none"
  [[ "$mode" == auto && "$CTX_CI" == true ]] || return 0
  if [[ "$CICD_IS_RELEASE" == true ]]; then
    if release_is_latest; then echo latest
    else log_info "${CICD_ARTIFACT_VERSION} is older than the latest release: the latest tag is not moved"
    fi
  elif [[ -z "$CTX_PR_ID" && -n "$CTX_BRANCH" ]]; then
    if [[ -n "${CTX_DEFAULT_BRANCH:-}" ]]; then
      [[ "$CTX_BRANCH" == "$CTX_DEFAULT_BRANCH" ]] && echo dev
    elif [[ "$CTX_BRANCH" == main || "$CTX_BRANCH" == master ]]; then
      echo dev
    fi
  fi
  return 0
}

_package_zip() {
  tech_detect
  version_resolve
  local src name out stage
  src="$(opt source CICD_PACKAGE_SOURCE .)"
  name="$(opt name CICD_PACKAGE_NAME "$CTX_REPO_SLUG")"
  validate_regex "--name" "$name" '^[A-Za-z0-9][A-Za-z0-9._-]*$' 'a file name'
  validate_dir "--source" "$src"
  out="$CICD_ARTIFACTS_DIR/${name}-${CICD_ARTIFACT_VERSION}.zip"

  local -a includes=() excludes=()
  mapfile -t includes < <(opt_list include CICD_PACKAGE_INCLUDES)
  mapfile -t excludes < <(opt_list exclude CICD_PACKAGE_EXCLUDES)

  if ((${#includes[@]})); then
    stage="$(tmp_dir)"
    local pattern
    local -a matches=()
    for pattern in "${includes[@]}"; do
      [[ -z "$pattern" ]] && continue
      local -a found=()
      mapfile -t found < <(cd "$src" && { compgen -G "$pattern" || true; })
      ((${#found[@]})) || die_pre "--include '${pattern}' matched no files in ${src}"
      matches+=("${found[@]}")
    done
    (cd "$src" && tar -cf - -- "${matches[@]}") | (cd "$stage" && tar -xf -)
    src="$stage"
  fi
  zip_dir "$src" "$out" "${excludes[@]}"
  artifacts_add zip "$out"
}
