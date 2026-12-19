# shellcheck shell=bash
# Deploy target: Amazon ECS. Registers a new task definition revision with the
# new image (everything else is kept from the current revision), updates the
# service and waits for the rollout. Enable the ECS deployment circuit breaker
# on the service for automatic rollback of failed deployments.

_ecs_current_task_definition() {
  local td
  td="$(aws ecs describe-services --cluster "$ECS_CLUSTER" --services "$ECS_SERVICE" \
    --query 'services[0].taskDefinition' --output text)"
  [[ -n "$td" && "$td" != None ]] || die_pre "ECS service '${ECS_SERVICE}' not found in cluster '${ECS_CLUSTER}'."
  printf '%s' "$td"
}

# _ecs_rollout_status EXPECTED_TASK_DEFINITION : poll_until callback
_ecs_rollout_status() {
  local expected="$1" out td state running desired
  out="$(aws ecs describe-services --cluster "$ECS_CLUSTER" --services "$ECS_SERVICE" \
    --query 'services[0].deployments[?status==`PRIMARY`]|[0].[taskDefinition,rolloutState,runningCount,desiredCount]' \
    --output text)" || return 1
  read -r td state running desired <<< "$out"
  if [[ "$td" != "$expected" ]]; then
    log_error "Primary deployment is ${td##*/}, expected ${expected##*/} (rolled back by the circuit breaker?)"
    return 2
  fi
  log_info "Rollout ${state}: ${running}/${desired} tasks running"
  case "$state" in
    COMPLETED) return 0 ;;
    FAILED) return 2 ;;
    *) return 1 ;;
  esac
}

_ecs_update_and_wait() {
  local task_definition="$1"
  run_mut aws ecs update-service --cluster "$ECS_CLUSTER" --service "$ECS_SERVICE" \
    --task-definition "$task_definition" --query 'service.serviceArn' --output text >&2
  is_dry_run && return 0
  if [[ "$ECS_WAIT" == true ]]; then
    poll_until "$(duration_to_seconds "$ECS_TIMEOUT")" 15 _ecs_rollout_status "$task_definition" \
      || die "ECS deployment did not complete successfully. Check the service events in the ECS console."
    log_success "Service ${ECS_SERVICE} is stable on ${task_definition##*/}"
  fi
}

ecs_deploy() {
  aws_auth
  require_cmd jq
  local current td_json container new_def_file new_td
  current="$(_ecs_current_task_definition)"
  td_json="$(aws ecs describe-task-definition --task-definition "$current" --include TAGS --output json)"

  container="$ECS_CONTAINER"
  if [[ -z "$container" ]]; then
    if [[ "$(jq '.taskDefinition.containerDefinitions | length' <<< "$td_json")" == 1 ]]; then
      container="$(jq -r '.taskDefinition.containerDefinitions[0].name' <<< "$td_json")"
    else
      container="$ECS_SERVICE"
    fi
  fi
  jq -e --arg c "$container" 'any(.taskDefinition.containerDefinitions[]; .name == $c)' <<< "$td_json" >/dev/null \
    || die_usage "Container '${container}' not found in ${current##*/}. Set --container / CICD_ECS_CONTAINER."

  new_def_file="$(tmp_file .json)"
  jq --arg c "$container" --arg img "$DEPLOY_IMAGE" '
    (.tags // []) as $tags
    | .taskDefinition
    | .containerDefinitions |= map(if .name == $c then .image = $img else . end)
    | del(.taskDefinitionArn, .revision, .status, .requiresAttributes, .compatibilities,
          .registeredAt, .registeredBy, .deregisteredAt)
    | if ($tags | length) > 0 then .tags = $tags else . end' <<< "$td_json" > "$new_def_file"

  log_info "Current task definition: ${current##*/}"
  log_info "Container '${container}' -> ${DEPLOY_IMAGE}"
  if is_dry_run; then
    run_mut aws ecs register-task-definition --cli-input-json "file://${new_def_file}"
    new_td="(dry-run)"
  else
    new_td="$(run aws ecs register-task-definition --cli-input-json "file://${new_def_file}" \
      --query 'taskDefinition.taskDefinitionArn' --output text)"
    log_info "Registered ${new_td##*/}"
  fi
  _ecs_update_and_wait "$new_td"

  report_set cluster "$ECS_CLUSTER"
  report_set service "$ECS_SERVICE"
  report_set previous_task_definition "$current"
  report_set task_definition "$new_td"
  state_write deploy-ecs "PREVIOUS_TASK_DEFINITION=${current}" "TASK_DEFINITION=${new_td}"
}

ecs_rollback() {
  aws_auth
  local current family target="" arn found=false
  current="$(_ecs_current_task_definition)"
  family="${current##*/}"
  family="${family%:*}"

  if [[ "$ROLLBACK_TO" =~ ^arn: ]]; then
    target="$ROLLBACK_TO"
  elif [[ "$ROLLBACK_TO" =~ ^[0-9]+$ ]]; then
    target="${family}:${ROLLBACK_TO}"
  elif [[ -n "$ROLLBACK_TO" ]]; then
    die_usage "--to must be a task definition revision number or ARN"
  else
    # Previous ACTIVE revision older than the current one.
    for arn in $(aws ecs list-task-definitions --family-prefix "$family" --status ACTIVE --sort DESC \
        --query 'taskDefinitionArns' --output text); do
      if [[ "$found" == true ]]; then target="$arn"; break; fi
      [[ "$arn" == "$current" ]] && found=true
    done
    [[ -n "$target" ]] || die_pre "No previous ACTIVE revision found for task definition family '${family}'."
  fi

  log_info "Rolling back ${ECS_SERVICE}: ${current##*/} -> ${target##*/}"
  _ecs_update_and_wait "$target"
  report_set cluster "$ECS_CLUSTER"
  report_set service "$ECS_SERVICE"
  report_set previous_task_definition "$current"
  report_set task_definition "$target"
}
