# shellcheck shell=bash
# Publish targets for the Docker image built with `cicd package docker`:
# Amazon ECR and GitHub Container Registry (GHCR).

# _image_load : the image of `cicd package docker` (in this job, or loaded from
# the archive saved with --save and shared as an artifact).
_image_load() {
  docker_require
  state_read image || die_pre "No image built in this job. Run 'cicd package docker' first (or share .cicd/ as an artifact with 'cicd package docker --save')."
  IMAGE_FIRST_TAG="${IMAGE_TAGS%% *}"
  if ! docker image inspect "${IMAGE_NAME}:${IMAGE_FIRST_TAG}" >/dev/null 2>&1; then
    [[ -n "${IMAGE_ARCHIVE:-}" && -f "$IMAGE_ARCHIVE" ]] \
      || die_pre "Image ${IMAGE_NAME}:${IMAGE_FIRST_TAG} not found locally and no saved archive available."
    run docker load -i "$IMAGE_ARCHIVE"
  fi
}

# _image_push TARGET EXTRA_TAGS STATE : tags and pushes the image to TARGET
# (registry/repository) and records it in .cicd/STATE.env. The channel tag
# (dev, latest) goes last: if the registry rejects moving it (an ECR repository
# with immutable tags), the publication only warns, since deploys use the
# version tag.
_image_push() {
  local target="$1" extra_tags="$2" state="$3" first="$IMAGE_FIRST_TAG" tag
  for tag in $IMAGE_TAGS $extra_tags; do
    validate_regex "image tag" "$tag" '^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$' 'a valid Docker tag'
    run docker tag "${IMAGE_NAME}:${first}" "${target}:${tag}"
    run_mut retry 3 5 docker push "${target}:${tag}"
  done
  local pushed_channels=""
  for tag in ${IMAGE_CHANNELS:-}; do
    run docker tag "${IMAGE_NAME}:${first}" "${target}:${tag}"
    if run_mut retry 2 5 docker push "${target}:${tag}"; then
      pushed_channels+="${pushed_channels:+ }${tag}"
    else
      log_warn "Could not move the channel tag ${tag} of ${target}. If the repository has immutable tags, exclude dev and latest from the immutability (ECR: tag immutability exclusion filters) or set --channel none in package docker."
    fi
  done
  local digest=""
  if ! is_dry_run; then
    digest="$(docker image inspect --format '{{range .RepoDigests}}{{println .}}{{end}}' "${target}:${first}" | grep -F "${target}@" | head -n1 || true)"
  fi
  state_write "$state" "IMAGE_URI=${target}:${first}" "IMAGE_REPOSITORY=${target}" "IMAGE_TAG=${first}" "IMAGE_DIGEST=${digest}"
  report_set image "${target}:${first}"
  report_set tags "$IMAGE_TAGS $extra_tags"
  report_set channel "$pushed_channels"
  report_set digest "$digest"
  log_success "Published ${target}:${first}${digest:+ (${digest##*@})}"
}

ecr_publish() {
  local repository="$1" registry="$2" extra_tags="$3"
  _image_load
  aws_auth
  [[ -n "$registry" ]] || registry="$(ecr_registry)"
  ecr_login "$registry"
  _image_push "${registry}/${repository}" "$extra_tags" publish-ecr
}

# ghcr_publish REPOSITORY EXTRA_TAGS : ghcr.io/<repository>, logged in with the
# GitHub token (the job needs 'permissions: packages: write').
ghcr_publish() {
  local repository="$1" extra_tags="$2"
  _image_load
  github_packages_params
  log_info "Logging in to ghcr.io as ${GITHUB_PACKAGES_USER}"
  printf '%s' "$GITHUB_PACKAGES_TOKEN" | run_mut docker login ghcr.io --username "$GITHUB_PACKAGES_USER" --password-stdin >/dev/null
  _image_push "ghcr.io/${repository}" "$extra_tags" publish-ghcr
}
