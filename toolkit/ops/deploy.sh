# shellcheck shell=bash
# cicd deploy - deploy an artifact to an environment.

usage() {
  cat <<'EOF'
Usage: cicd deploy <eks|ecs|ec2|s3|lambda|github-pages> [options]

Deployments should run in a job with a GitHub environment ('environment: <env>'),
so per-environment values come from its variables and secrets, its protection
rules apply and every deployment is tracked by GitHub; pass the same name with
--environment (the 'environment' input of the cicd action). Protected
environments (CICD_PROTECTED_ENVIRONMENTS, default: ^(prod|production|pro|prd)$)
only accept final release versions. The AWS targets require CICD_AWS_ROLE_ARN +
CICD_AWS_REGION and an OIDC token ('permissions: id-token: write').

Common options:
  --environment NAME     Target environment (required)                         [CICD_ENVIRONMENT]
  --version VERSION      Version to deploy (default: version built in this pipeline) [CICD_VERSION]
  --allow-prerelease     Allow non-release versions in protected environments
  --timeout DURATION     Max wait, e.g. 600s, 10m (default: 10m)          [CICD_DEPLOY_TIMEOUT]
  --wait                 Wait for completion (default: true; --wait=false)  [CICD_DEPLOY_WAIT]

cicd deploy eks          Helm upgrade --install (corporate chart by default), auto-rollback on failure
  --cluster NAME         EKS cluster (required)                            [CICD_EKS_CLUSTER]
  --namespace NS         Namespace (default: repository slug)              [CICD_EKS_NAMESPACE]
  --release NAME         Helm release (default: repository slug)           [CICD_HELM_RELEASE]
  --chart REF            Chart path/OCI ref (default: corporate chart)     [CICD_HELM_CHART]
  --chart-version V      Chart version for remote charts                   [CICD_HELM_CHART_VERSION]
  --values FILE          Values file (repeatable). deploy/values.yaml and
                         deploy/values-<env>.yaml are added when present   [CICD_HELM_VALUES]
  --set KEY=VALUE        Helm value (repeatable)                           [CICD_HELM_SET]
  --create-namespace     Create the namespace if missing                   [CICD_EKS_CREATE_NAMESPACE]
  --image URI            Full image reference (default: ECR repo:version)  [CICD_DEPLOY_IMAGE]
  Optional: CICD_EKS_ROLE_ARN (cluster access role), CICD_ECR_REPOSITORY

cicd deploy ecs          New task definition revision with the image + service update
  --cluster NAME         ECS cluster (required)                            [CICD_ECS_CLUSTER]
  --service NAME         Service (default: repository slug)                [CICD_ECS_SERVICE]
  --container NAME       Container to update (default: single container or service name) [CICD_ECS_CONTAINER]
  --image URI            Full image reference (default: ECR repo:version)  [CICD_DEPLOY_IMAGE]

cicd deploy ec2          AWS CodeDeploy deployment of a zip/tgz bundle with appspec.yml, or of
                         a Docker image (--image / --docker: generated bundle that pulls the
                         image and replaces the container, then checks --health-path)
  --application NAME     CodeDeploy application (default: repository slug) [CICD_CODEDEPLOY_APPLICATION]
  --deployment-group G   Deployment group (default: environment name)      [CICD_CODEDEPLOY_GROUP]
  --bundle FILE          Bundle (default: first zip in .cicd/artifacts)    [CICD_CODEDEPLOY_BUNDLE]
  --s3-bucket BUCKET     Bucket for bundles                                [CICD_CODEDEPLOY_BUCKET]
  --s3-prefix PREFIX     Key prefix in the bucket                          [CICD_CODEDEPLOY_PREFIX]
  --s3-location URI      Deploy an already uploaded bundle                 [CICD_CODEDEPLOY_S3_LOCATION]
  --deployment-config C  Deployment configuration name                     [CICD_CODEDEPLOY_CONFIG]
  --image URI            Run this image (implies --docker)                 [CICD_DEPLOY_IMAGE]
  --docker               Run the image of this pipeline (publish ecr) or ECR repo:version [CICD_EC2_DOCKER]
  --port HOST:CONTAINER  Published port (default: 80:8080)                 [CICD_EC2_PORT]
  --health-path PATH     Checked on the instance after the start, empty to skip
                         (default: /health)                                [CICD_EC2_HEALTH_PATH]
  --container NAME       Container name (default: repository slug)         [CICD_EC2_CONTAINER]
  --env-file PATH        Environment file on the instances, if present
                         (default: /etc/<container>.env)                   [CICD_EC2_ENV_FILE]
  Docker needs Docker, the AWS CLI and the CodeDeploy agent on the instances and an
  instance role that can pull from ECR.

cicd deploy s3           Static site to S3 (+ CloudFront invalidation)
  --bucket NAME          Website bucket (required)                         [CICD_S3_BUCKET]
  --prefix PREFIX        Key prefix                                        [CICD_S3_PREFIX]
  --source DIR           Site directory (default: .cicd/artifacts/static or dist) [CICD_S3_SOURCE]
  --distribution-id ID   CloudFront distribution to invalidate             [CICD_CLOUDFRONT_DISTRIBUTION_ID]
  --invalidation-paths P Paths to invalidate (default: "/*")               [CICD_CLOUDFRONT_INVALIDATION_PATHS]
  --releases-uri S3_URI  Keep each version here (enables rollback)         [CICD_S3_RELEASES_URI]
  --delete               Remove files not present in the source (default: true) [CICD_S3_DELETE]
  --cache-control-assets / --cache-control-html   Cache-Control headers
  --wait-invalidation    Wait for the invalidation to complete             [CICD_CLOUDFRONT_WAIT]

cicd deploy github-pages Static site on the GitHub Pages branch, one commit per deployment
  --source DIR           Site directory (default: .cicd/artifacts/static or dist) [CICD_PAGES_SOURCE]
  --branch NAME          Branch published by Pages (default: gh-pages)     [CICD_PAGES_BRANCH]
  --prefix PATH          Only this folder of the branch (several sites)    [CICD_PAGES_PREFIX]
  --cname DOMAIN         Custom domain (CNAME file)                        [CICD_PAGES_CNAME]
  Pages must publish the branch (Settings > Pages > Deploy from a branch). The push
  uses the credentials of actions/checkout ('permissions: contents: write') or
  CICD_GIT_TOKEN. Pages sites are public, also for private repositories, except
  with GitHub Enterprise Cloud.

cicd deploy lambda       New code + published version + alias switch (rollback = alias back)
  --function NAME|ARN    Function (default: repository slug)               [CICD_LAMBDA_FUNCTION]
  --alias NAME           Alias that receives the traffic (default: live)   [CICD_LAMBDA_ALIAS]
  --package FILE         Zip/jar for zip functions (default: first zip, else
                         the only jar in .cicd/artifacts)                  [CICD_LAMBDA_PACKAGE]
  --image URI            Image for container functions (default: ECR repo:version) [CICD_DEPLOY_IMAGE]
  --s3-bucket BUCKET     Upload the package to S3 first (required > 50 MB) [CICD_LAMBDA_S3_BUCKET]
  --s3-prefix PREFIX     Key prefix (default: lambda/<slug>)               [CICD_LAMBDA_S3_PREFIX]
  The package type (zip or image) is read from the function.

Common: --tech, --project-dir, --dry-run, --debug
EOF
}

op_main() {
  local target="${1:-}"
  case "$target" in
    -h|--help|"") usage; [[ -n "$target" ]] && exit 0; exit "$E_USAGE" ;;
  esac
  shift
  validate_enum "deploy target" "$target" "$DEPLOY_TARGETS"

  # github-pages -> github_pages_params, GITHUB_PAGES_SPEC...
  local fn="${target//-/_}"
  local spec_var="${fn^^}_SPEC"
  local spec="${!spec_var} $DEPLOY_COMMON_SPEC version= allow-prerelease"
  [[ "$target" == eks || "$target" == ecs || "$target" == lambda || "$target" == ec2 ]] && spec+=" image="
  cli_init "$spec" "$@"
  op_begin "$target"

  deploy_common_params
  "${fn}_params"
  _deploy_resolve_version "$target"
  _deploy_guard_protected

  log_info "Deploying version ${DEPLOY_VERSION} to '${CTX_ENVIRONMENT}' (${target})"
  report_set version "$DEPLOY_VERSION"
  case "$target" in
    eks) eks_deploy ;;
    ecs) ecs_deploy ;;
    ec2) ec2_deploy ;;
    s3) s3_static_deploy ;;
    lambda) lambda_deploy ;;
    github-pages) github_pages_deploy ;;
  esac
}

# _deploy_resolve_version TARGET : sets DEPLOY_VERSION and, for EKS and ECS,
# DEPLOY_IMAGE / DEPLOY_IMAGE_REPOSITORY / DEPLOY_IMAGE_TAG.
_deploy_resolve_version() {
  local target="$1" explicit image=""
  explicit="$(opt version CICD_VERSION)"
  [[ "$target" == eks || "$target" == ecs || "$target" == lambda || "$target" == ec2 ]] && image="$(opt image CICD_DEPLOY_IMAGE)"

  if [[ -n "$explicit" ]]; then
    ver_valid "$explicit" || die_usage "Invalid --version '${explicit}'"
    DEPLOY_VERSION="$explicit"
  elif [[ -n "$image" && "${image##*/}" == *:* ]]; then
    DEPLOY_VERSION="${image##*:}"
  else
    tech_detect
    version_resolve
    DEPLOY_VERSION="$CICD_ARTIFACT_VERSION"
  fi

  # Lambda resolves the image later, only for functions packaged as images.
  DEPLOY_IMAGE_INPUT="$image"
  if [[ "$target" == eks || "$target" == ecs || ( "$target" == ec2 && "$EC2_DOCKER" == true ) ]]; then
    deploy_image_resolve "$image"
  fi
}

_deploy_guard_protected() {
  local protected="${CICD_PROTECTED_ENVIRONMENTS:-^(prod|production|pro|prd)$}"
  [[ "$CTX_ENVIRONMENT" =~ $protected ]] || return 0
  if ver_is_prerelease "$DEPLOY_VERSION" && [[ "$(opt_bool allow-prerelease CICD_ALLOW_PRERELEASE false)" != true ]]; then
    die_pre "Environment '${CTX_ENVIRONMENT}' is protected: only release versions can be deployed (got ${DEPLOY_VERSION}). Deploy from a release tag pipeline or pass --version."
  fi
  log_info "Protected environment '${CTX_ENVIRONMENT}': release version ${DEPLOY_VERSION} accepted"
}
