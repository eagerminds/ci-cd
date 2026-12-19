# shellcheck shell=bash
# Deploy target: AWS Lambda. Updates the code of the function (zip/jar or
# container image, as the function is configured), publishes an immutable
# version described with the application version, build and commit, and points
# the alias to it. Callers invoke the alias, so a rollback just moves the alias
# back. Publishing versions is also what Lambda SnapStart (Java) needs.

_lambda_alias_version() {
  aws lambda get-alias --function-name "$LAMBDA_FUNCTION" --name "$LAMBDA_ALIAS" \
    --query FunctionVersion --output text 2>/dev/null || true
}

# _lambda_update_status : poll_until callback for the code update.
_lambda_update_status() {
  local status
  status="$(aws lambda get-function-configuration --function-name "$LAMBDA_FUNCTION" \
    --query LastUpdateStatus --output text)" || return 1
  log_info "Code update: ${status}"
  case "$status" in
    Successful) return 0 ;;
    Failed) return 2 ;;
    *) return 1 ;;
  esac
}

# _lambda_version_state VERSION : poll_until callback for a published version
# (Pending while Lambda prepares it, e.g. the SnapStart snapshot).
_lambda_version_state() {
  local state
  state="$(aws lambda get-function-configuration --function-name "$LAMBDA_FUNCTION" --qualifier "$1" \
    --query State --output text)" || return 1
  log_info "Version $1: ${state}"
  case "$state" in
    Active) return 0 ;;
    Failed|Inactive) return 2 ;;
    *) return 1 ;;
  esac
}

# _lambda_point_alias VERSION DESCRIPTION : update (or create) the alias.
_lambda_point_alias() {
  local version="$1" description="$2"
  if [[ -n "$(_lambda_alias_version)" ]]; then
    run_mut aws lambda update-alias --function-name "$LAMBDA_FUNCTION" --name "$LAMBDA_ALIAS" \
      --function-version "$version" --description "$description" --query AliasArn --output text >&2
  else
    log_info "Alias '${LAMBDA_ALIAS}' does not exist yet: creating it"
    run_mut aws lambda create-alias --function-name "$LAMBDA_FUNCTION" --name "$LAMBDA_ALIAS" \
      --function-version "$version" --description "$description" --query AliasArn --output text >&2
  fi
}

lambda_deploy() {
  aws_auth
  local package_type previous code_args=() description
  package_type="$(aws lambda get-function-configuration --function-name "$LAMBDA_FUNCTION" \
    --query PackageType --output text 2>/dev/null)" \
    || die_pre "Lambda function '${LAMBDA_FUNCTION}' not found (create it with your infrastructure code first)."
  previous="$(_lambda_alias_version)"

  if [[ "$package_type" == Image ]]; then
    deploy_image_resolve "${DEPLOY_IMAGE_INPUT:-}"
    log_info "Function ${LAMBDA_FUNCTION} (image) -> ${DEPLOY_IMAGE}"
    code_args=(--image-uri "$DEPLOY_IMAGE")
  else
    local package="${LAMBDA_PACKAGE:-}" size
    [[ -n "$package" ]] || package="$(lambda_default_package)"
    [[ -n "$package" ]] || die_pre "No deployment package: run 'cicd package' first (zip or jar in .cicd/artifacts) or pass --package."
    validate_file "--package / CICD_LAMBDA_PACKAGE" "$package"
    [[ "$package" == *.zip || "$package" == *.jar ]] || die_usage "Lambda packages must be .zip or .jar (got ${package})."
    log_info "Function ${LAMBDA_FUNCTION} (zip) <- ${package}"
    if [[ -n "$LAMBDA_S3_BUCKET" ]]; then
      local key
      key="${LAMBDA_S3_PREFIX%/}/${DEPLOY_VERSION}/${package##*/}"
      key="${key#/}"
      run_mut aws s3 cp --only-show-errors "$package" "s3://${LAMBDA_S3_BUCKET}/${key}" \
        --metadata "commit=${CTX_COMMIT},build=${CTX_BUILD_NUMBER},version=${DEPLOY_VERSION}"
      code_args=(--s3-bucket "$LAMBDA_S3_BUCKET" --s3-key "$key")
      report_set package_uri "s3://${LAMBDA_S3_BUCKET}/${key}"
    else
      size="$(wc -c < "$package" | tr -d ' ')"
      (( size <= 50 * 1024 * 1024 )) \
        || die_pre "${package} is larger than 50 MB: set --s3-bucket / CICD_LAMBDA_S3_BUCKET to upload it through S3."
      code_args=(--zip-file "fileb://${package}")
    fi
    report_set package "$package"
  fi

  log_info "Alias '${LAMBDA_ALIAS}' currently on version ${previous:-(none)}"
  run_mut aws lambda update-function-code --function-name "$LAMBDA_FUNCTION" "${code_args[@]}" \
    --query CodeSha256 --output text >&2

  description="${DEPLOY_VERSION} build ${CTX_BUILD_NUMBER:-local} commit ${CTX_SHORT_SHA:-unknown}"
  local new_version
  if is_dry_run; then
    run_mut aws lambda publish-version --function-name "$LAMBDA_FUNCTION" --description "$description"
    new_version="(dry-run)"
  else
    poll_until "$(duration_to_seconds "$LAMBDA_TIMEOUT")" 5 _lambda_update_status \
      || die "The code update of ${LAMBDA_FUNCTION} failed. Check LastUpdateStatusReason in the Lambda console."
    new_version="$(run aws lambda publish-version --function-name "$LAMBDA_FUNCTION" \
      --description "$description" --query Version --output text)"
    log_info "Published version ${new_version}"
    if [[ "$LAMBDA_WAIT" == true ]]; then
      poll_until "$(duration_to_seconds "$LAMBDA_TIMEOUT")" 5 _lambda_version_state "$new_version" \
        || die "Version ${new_version} of ${LAMBDA_FUNCTION} did not become active; the alias was not changed."
    fi
  fi
  _lambda_point_alias "$new_version" "$DEPLOY_VERSION"
  is_dry_run || log_success "Alias '${LAMBDA_ALIAS}' -> version ${new_version} (${DEPLOY_VERSION})"

  report_set function "$LAMBDA_FUNCTION"
  report_set alias "$LAMBDA_ALIAS"
  report_set previous_function_version "$previous"
  report_set function_version "$new_version"
  state_write deploy-lambda "PREVIOUS_FUNCTION_VERSION=${previous}" "FUNCTION_VERSION=${new_version}"
}

# lambda_rollback : --to VERSION_NUMBER | APPLICATION_VERSION, default: the
# newest published version older than the current one of the alias.
lambda_rollback() {
  aws_auth
  local current target="" versions v
  current="$(_lambda_alias_version)"
  [[ -n "$current" && "$current" != None ]] \
    || die_pre "Alias '${LAMBDA_ALIAS}' not found in function '${LAMBDA_FUNCTION}'."

  if [[ "$ROLLBACK_TO" =~ ^[0-9]+$ ]]; then
    target="$ROLLBACK_TO"
  elif [[ -n "$ROLLBACK_TO" ]]; then
    ver_valid "$ROLLBACK_TO" || die_usage "--to must be a Lambda version number or an application version"
    # Versions are described "<application version> build <n> commit <sha>": the newest match wins.
    target="$(aws lambda list-versions-by-function --function-name "$LAMBDA_FUNCTION" \
      --query "Versions[?starts_with(Description, '${ROLLBACK_TO} ')].Version" --output text \
      | tr '\t' '\n' | grep -E '^[0-9]+$' | sort -n | tail -n1 || true)"
    [[ -n "$target" ]] || die_pre "No published version of ${LAMBDA_FUNCTION} for application version ${ROLLBACK_TO}."
  else
    versions="$(aws lambda list-versions-by-function --function-name "$LAMBDA_FUNCTION" \
      --query 'Versions[].Version' --output text)"
    for v in $(tr '\t' '\n' <<< "$versions" | grep -E '^[0-9]+$' | sort -n); do
      if (( v < current )); then target="$v"; fi
    done
    [[ -n "$target" ]] || die_pre "No published version older than ${current} in ${LAMBDA_FUNCTION}."
  fi
  [[ "$target" != "$current" ]] || die_pre "Alias '${LAMBDA_ALIAS}' is already on version ${current}."

  local description
  description="$(aws lambda get-function-configuration --function-name "$LAMBDA_FUNCTION" --qualifier "$target" \
    --query Description --output text 2>/dev/null)" || die_pre "Version ${target} of ${LAMBDA_FUNCTION} not found."
  log_info "Rolling back alias '${LAMBDA_ALIAS}': version ${current} -> ${target} (${description})"
  _lambda_point_alias "$target" "rollback: ${description%% *}"
  is_dry_run || log_success "Alias '${LAMBDA_ALIAS}' -> version ${target}"

  report_set function "$LAMBDA_FUNCTION"
  report_set alias "$LAMBDA_ALIAS"
  report_set previous_function_version "$current"
  report_set function_version "$target"
}
