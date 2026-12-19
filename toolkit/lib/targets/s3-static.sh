# shellcheck shell=bash
# Deploy target: static website on S3 (+ CloudFront).
#
# Hashed assets are uploaded first with a long cache; HTML files last with
# no-cache, so clients never load HTML pointing to missing assets. When a
# releases location is configured (--releases-uri), each deployed version is
# kept there and recorded in HISTORY, enabling `cicd rollback s3`.

# _static_sync SOURCE DESTINATION : two-pass sync with cache headers.
_static_sync() {
  local src="$1" dst="$2"
  local -a del=()
  [[ "$S3_DELETE" == true ]] && del=(--delete)
  local -a meta=()
  [[ "$src" == s3://* ]] && meta=(--metadata-directive REPLACE)
  run_mut aws s3 sync "$src" "$dst" --only-show-errors "${del[@]}" "${meta[@]}" \
    --exclude '*.html' --cache-control "$S3_CACHE_ASSETS"
  run_mut aws s3 sync "$src" "$dst" --only-show-errors "${del[@]}" "${meta[@]}" \
    --exclude '*' --include '*.html' --cache-control "$S3_CACHE_HTML" --content-type 'text/html; charset=utf-8'
}

_static_invalidate() {
  [[ -n "$S3_DISTRIBUTION_ID" ]] || return 0
  local -a paths=()
  read -ra paths <<< "$S3_INVALIDATION_PATHS"
  if is_dry_run; then
    run_mut aws cloudfront create-invalidation --distribution-id "$S3_DISTRIBUTION_ID" --paths "${paths[@]}"
    return 0
  fi
  local id
  id="$(run aws cloudfront create-invalidation --distribution-id "$S3_DISTRIBUTION_ID" \
    --paths "${paths[@]}" --query 'Invalidation.Id' --output text)"
  log_info "CloudFront invalidation ${id} created"
  report_set invalidation_id "$id"
  if [[ "$S3_WAIT_INVALIDATION" == true ]]; then
    run aws cloudfront wait invalidation-completed --distribution-id "$S3_DISTRIBUTION_ID" --id "$id"
  fi
}

_static_history_append() {
  local entry="$1" hist
  [[ -n "$S3_RELEASES_URI" ]] || return 0
  hist="$(tmp_file)"
  aws s3 cp --only-show-errors "${S3_RELEASES_URI%/}/HISTORY" "$hist" 2>/dev/null || : > "$hist"
  printf '%s\t%s\t%s\t%s\n' "$entry" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$CTX_COMMIT" "$CTX_BUILD_NUMBER" >> "$hist"
  run_mut aws s3 cp --only-show-errors "$hist" "${S3_RELEASES_URI%/}/HISTORY"
}

_static_destination() { printf 's3://%s%s' "$S3_BUCKET" "${S3_PREFIX:+/${S3_PREFIX#/}}"; }

s3_static_deploy() {
  aws_auth
  validate_dir "--source" "$S3_SOURCE"
  [[ -f "$S3_SOURCE/index.html" ]] || log_warn "No index.html in ${S3_SOURCE}"
  local dst
  dst="$(_static_destination)"
  if [[ -n "$S3_RELEASES_URI" ]]; then
    run_mut aws s3 sync "$S3_SOURCE" "${S3_RELEASES_URI%/}/${DEPLOY_VERSION}/" --only-show-errors --delete
  fi
  _static_sync "$S3_SOURCE" "$dst"
  _static_history_append "$DEPLOY_VERSION"
  _static_invalidate
  report_set destination "$dst"
  report_set distribution_id "$S3_DISTRIBUTION_ID"
  log_success "Deployed ${DEPLOY_VERSION} to ${dst}"
}

s3_static_rollback() {
  aws_auth
  require_value "--releases-uri / CICD_S3_RELEASES_URI (required for rollback)" "$S3_RELEASES_URI"
  local target="$ROLLBACK_TO" hist dst
  if [[ -z "$target" ]]; then
    hist="$(tmp_file)"
    aws s3 cp --only-show-errors "${S3_RELEASES_URI%/}/HISTORY" "$hist" \
      || die_pre "No deployment HISTORY found in ${S3_RELEASES_URI}"
    # Last entry is the current version; pick the most recent different one.
    local current
    current="$(tail -n1 "$hist" | cut -f1)"
    target="$(cut -f1 "$hist" | grep -vxF "$current" | tail -n1 || true)"
    [[ -n "$target" ]] || die_pre "No previous version found in HISTORY (current: ${current})."
  fi
  dst="$(_static_destination)"
  log_info "Rolling back ${dst} to version ${target}"
  _static_sync "${S3_RELEASES_URI%/}/${target}/" "$dst"
  _static_history_append "$target"
  _static_invalidate
  report_set destination "$dst"
  report_set rolled_back_to "$target"
}
