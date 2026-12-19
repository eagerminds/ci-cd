# shellcheck shell=bash
# cicd rollback - restore the previous (or a given) deployment.

usage() {
  cat <<'EOF'
Usage: cicd rollback <eks|ecs|ec2|s3|lambda|github-pages> [--to REF] [options]

Restores the previous deployment of the environment (or the one given with
--to). Use it from a manual step/custom pipeline with 'deployment: <env>' so it
gets the same deployment variables as the deploy step.

  eks   helm rollback             --to = Helm revision (default: previous revision)
  ecs   service -> older revision --to = task definition revision number or ARN
                                  (default: previous ACTIVE revision)
  ec2   CodeDeploy redeploy       --to = deployment ID whose revision is redeployed
                                  (default: last successful revision different from current)
  s3    restore from releases     --to = version (default: previous version in HISTORY;
                                  requires --releases-uri / CICD_S3_RELEASES_URI)
  lambda alias -> older version   --to = Lambda version number or application version
                                  (default: previous published version)
  github-pages commit restoring   --to = version (default: previous deployment in the
               a deployment       history of the branch, of the same --prefix)

Target options are the same as 'cicd deploy <target>' (cluster, namespace,
release, service, application, bucket, distribution-id...), plus:
  --environment NAME     Target environment (required)                         [CICD_ENVIRONMENT]
  --to REF               Revision/version to restore                       [CICD_ROLLBACK_TO]
  --timeout DURATION     Max wait (default: 10m)                           [CICD_DEPLOY_TIMEOUT]
  --wait                 Wait for completion (default: true)               [CICD_DEPLOY_WAIT]
  --dry-run, --debug
EOF
}

op_main() {
  local target="${1:-}"
  case "$target" in
    -h|--help|"") usage; [[ -n "$target" ]] && exit 0; exit "$E_USAGE" ;;
  esac
  shift
  validate_enum "rollback target" "$target" "$DEPLOY_TARGETS"

  local fn="${target//-/_}"
  local spec_var="${fn^^}_SPEC"
  cli_init "${!spec_var} $DEPLOY_COMMON_SPEC to=" "$@"
  op_begin "$target"

  deploy_common_params
  "${fn}_params"
  ROLLBACK_TO="$(opt to CICD_ROLLBACK_TO)"
  [[ -z "$ROLLBACK_TO" ]] || validate_regex "--to" "$ROLLBACK_TO" '^[A-Za-z0-9:/._-]+$' 'a revision, version, ID or ARN'

  log_warn "Rolling back '${CTX_ENVIRONMENT}' (${target}) to ${ROLLBACK_TO:-the previous deployment}"
  case "$target" in
    eks) eks_rollback ;;
    ecs) ecs_rollback ;;
    ec2) ec2_rollback ;;
    s3) s3_static_rollback ;;
    lambda) lambda_rollback ;;
    github-pages) github_pages_rollback ;;
  esac
}
