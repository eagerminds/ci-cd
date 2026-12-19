# shellcheck shell=bash
# Deploy target: Amazon EKS with Helm. Uses the corporate chart (charts/app)
# unless the application provides its own chart. Failed upgrades are rolled
# back automatically (helm --atomic / --rollback-on-failure).

eks_kubeconfig() {
  local cluster="$1" kubeconfig
  require_cmd kubectl
  require_cmd helm
  aws_auth
  kubeconfig="$(tmp_file .kubeconfig)"
  local -a role=()
  [[ -n "${CICD_EKS_ROLE_ARN:-}" ]] && role=(--role-arn "$CICD_EKS_ROLE_ARN")
  run aws eks update-kubeconfig --name "$cluster" --region "$AWS_REGION" --kubeconfig "$kubeconfig" "${role[@]}" >&2
  export KUBECONFIG="$kubeconfig"
}

# Helm 4 renamed --atomic to --rollback-on-failure.
_helm_rollback_flag() {
  if [[ "$(helm version --template '{{.Version}}' 2>/dev/null)" == v3.* ]]; then echo --atomic
  else echo --rollback-on-failure
  fi
}

# eks_deploy (uses EKS_* variables prepared by ops/deploy.sh)
eks_deploy() {
  eks_kubeconfig "$EKS_CLUSTER"
  local -a args=(upgrade --install "$EKS_RELEASE" "$EKS_CHART" --namespace "$EKS_NAMESPACE"
    --timeout "$EKS_TIMEOUT" --history-max "${CICD_HELM_HISTORY_MAX:-10}"
    --description "v${DEPLOY_VERSION} build #${CTX_BUILD_NUMBER} commit ${CTX_SHORT_SHA}")
  [[ "$EKS_CREATE_NAMESPACE" == true ]] && args+=(--create-namespace)
  local -a chart_args=()
  mapfile -t chart_args < <(eks_chart_args)
  args+=("${chart_args[@]}")
  if [[ "$EKS_WAIT" == true ]]; then args+=(--wait "$(_helm_rollback_flag)"); fi

  local f s
  while IFS= read -r f; do
    [[ -z "$f" ]] && continue
    validate_file "--values" "$f"
    args+=(-f "$f")
  done <<< "$EKS_VALUES"

  args+=(--set "${CICD_HELM_IMAGE_REPOSITORY_KEY:-image.repository}=${DEPLOY_IMAGE_REPOSITORY}"
         --set "${CICD_HELM_IMAGE_TAG_KEY:-image.tag}=${DEPLOY_IMAGE_TAG}"
         --set-string "cicd.version=${DEPLOY_VERSION}"
         --set-string "cicd.commit=${CTX_COMMIT}"
         --set-string "cicd.buildNumber=${CTX_BUILD_NUMBER}"
         --set-string "cicd.environment=${CTX_ENVIRONMENT}"
         --set-string "cicd.pipelineUrl=${CTX_PIPELINE_URL}")
  while IFS= read -r s; do
    [[ -n "$s" ]] && args+=(--set "$s")
  done <<< "$EKS_SET"

  run_mut helm "${args[@]}"

  if ! is_dry_run; then
    local revision
    revision="$(helm history "$EKS_RELEASE" -n "$EKS_NAMESPACE" --max 1 -o json | jq -r '.[-1].revision')"
    report_set helm_revision "$revision"
    run helm status "$EKS_RELEASE" -n "$EKS_NAMESPACE" >&2 || true
  fi
  report_set cluster "$EKS_CLUSTER"
  report_set namespace "$EKS_NAMESPACE"
  report_set release "$EKS_RELEASE"
}

eks_rollback() {
  eks_kubeconfig "$EKS_CLUSTER"
  log_info "Release history:"
  run helm history "$EKS_RELEASE" -n "$EKS_NAMESPACE" --max 5 >&2
  local -a args=(rollback "$EKS_RELEASE")
  [[ -n "$ROLLBACK_TO" ]] && args+=("$ROLLBACK_TO")
  args+=(--namespace "$EKS_NAMESPACE" --timeout "$EKS_TIMEOUT" --cleanup-on-fail)
  [[ "$EKS_WAIT" == true ]] && args+=(--wait)
  run_mut helm "${args[@]}"
  report_set cluster "$EKS_CLUSTER"
  report_set namespace "$EKS_NAMESPACE"
  report_set release "$EKS_RELEASE"
  report_set rolled_back_to "${ROLLBACK_TO:-previous}"
}
