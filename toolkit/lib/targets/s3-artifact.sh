# shellcheck shell=bash
# Publish target: S3 artifact store. Files are stored under
# <destination>/<artifact-version>/ so every build is kept and traceable.

s3_artifact_publish() {
  local destination="${1%/}" flat="$2"
  shift 2
  aws_auth
  local prefix="$destination"
  [[ "$flat" == true ]] || prefix="${destination}/${CICD_ARTIFACT_VERSION}"
  local f
  for f in "$@"; do
    [[ -e "$f" ]] || die_pre "Artifact not found: $f"
    if [[ -d "$f" ]]; then
      run_mut aws s3 cp --recursive --only-show-errors "$f" "${prefix}/$(basename "$f")/" \
        --metadata "commit=${CTX_COMMIT},build=${CTX_BUILD_NUMBER},version=${CICD_ARTIFACT_VERSION}"
    else
      run_mut aws s3 cp --only-show-errors "$f" "${prefix}/$(basename "$f")" \
        --metadata "commit=${CTX_COMMIT},build=${CTX_BUILD_NUMBER},version=${CICD_ARTIFACT_VERSION}"
    fi
    report_set "uploaded.$(basename "$f")" "${prefix}/$(basename "$f")"
  done
  state_write publish-s3 "ARTIFACT_URI=${prefix}"
  log_success "Published to ${prefix}/"
}
