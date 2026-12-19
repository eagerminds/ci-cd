# shellcheck shell=bash
# -----------------------------------------------------------------------------
# deploy-params.sh - parameters shared by `cicd deploy` and `cicd rollback`.
# Each target has a SPEC (CLI options) and a *_params function that resolves
# flags/environment variables into <TARGET>_* variables and validates them.
# Environment-specific values are usually variables of a GitHub environment.
# -----------------------------------------------------------------------------

[[ -n "${_CICD_DEPLOY_PARAMS_LOADED:-}" ]] && return 0
_CICD_DEPLOY_PARAMS_LOADED=1

readonly DEPLOY_TARGETS="eks|ecs|ec2|s3|lambda|github-pages"
readonly DEPLOY_COMMON_SPEC="environment= timeout= wait"

# deploy_common_params : environment (mandatory), timeout, wait.
deploy_common_params() {
  local env
  env="$(opt environment CICD_ENVIRONMENT)"
  require_value "--environment / CICD_ENVIRONMENT (the 'environment' input of the cicd action)" "$env"
  validate_regex "--environment" "$env" '^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$' 'an environment name'
  CTX_ENVIRONMENT="$env"
  export CICD_ENVIRONMENT="$env"
  DEPLOY_TIMEOUT="$(opt timeout CICD_DEPLOY_TIMEOUT 10m)"
  validate_duration "--timeout / CICD_DEPLOY_TIMEOUT" "$DEPLOY_TIMEOUT"
  DEPLOY_WAIT="$(opt_bool wait CICD_DEPLOY_WAIT true)"
  report_set environment "$env"
}

# --- EKS ---------------------------------------------------------------------
readonly EKS_SPEC="cluster= namespace= release= chart= chart-version= values+ set+ create-namespace"
eks_params() {
  EKS_CLUSTER="$(opt cluster CICD_EKS_CLUSTER)"
  require_value "--cluster / CICD_EKS_CLUSTER" "$EKS_CLUSTER"
  validate_regex "--cluster" "$EKS_CLUSTER" '^[A-Za-z0-9][A-Za-z0-9_-]{0,99}$' 'an EKS cluster name'
  EKS_NAMESPACE="$(opt namespace CICD_EKS_NAMESPACE "$CTX_REPO_SLUG")"
  validate_regex "--namespace" "$EKS_NAMESPACE" '^[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?$' 'a Kubernetes namespace'
  EKS_RELEASE="$(opt release CICD_HELM_RELEASE "$CTX_REPO_SLUG")"
  validate_regex "--release" "$EKS_RELEASE" '^[a-z0-9]([-a-z0-9]{0,51}[a-z0-9])?$' 'a Helm release name'
  local default_chart="$CICD_HOME/charts/app"
  [[ -d "$default_chart" ]] || default_chart="$CICD_HOME/../charts/app"   # running from a checkout
  EKS_CHART="$(opt chart CICD_HELM_CHART "$default_chart")"
  EKS_TIMEOUT="$DEPLOY_TIMEOUT"
  EKS_WAIT="$DEPLOY_WAIT"
  EKS_CREATE_NAMESPACE="$(opt_bool create-namespace CICD_EKS_CREATE_NAMESPACE false)"

  # Values: deploy/values.yaml + deploy/values-<env>.yaml (if present) + --values
  local dir="${CICD_HELM_VALUES_DIR:-deploy}" f
  EKS_VALUES=""
  for f in "$dir/values.yaml" "$dir/values-${CTX_ENVIRONMENT}.yaml"; do
    [[ -f "$f" ]] && EKS_VALUES+="${f}"$'\n'
  done
  EKS_VALUES+="$(opt_list values CICD_HELM_VALUES)"
  EKS_SET="$(opt_list set CICD_HELM_SET)"
  local s
  while IFS= read -r s; do
    [[ -z "$s" || "$s" == *=* ]] || die_usage "Invalid --set '${s}' (expected key=value)"
  done <<< "$EKS_SET"
}

# Chart version for remote/OCI charts.
eks_chart_args() {
  local v
  v="$(opt chart-version CICD_HELM_CHART_VERSION)"
  [[ -n "$v" ]] && printf '%s\n' --version "$v"
  return 0
}

# --- ECS ---------------------------------------------------------------------
readonly ECS_SPEC="cluster= service= container="
ecs_params() {
  ECS_CLUSTER="$(opt cluster CICD_ECS_CLUSTER)"
  require_value "--cluster / CICD_ECS_CLUSTER" "$ECS_CLUSTER"
  validate_name "--cluster" "$ECS_CLUSTER"
  ECS_SERVICE="$(opt service CICD_ECS_SERVICE "$CTX_REPO_SLUG")"
  validate_name "--service" "$ECS_SERVICE"
  ECS_CONTAINER="$(opt container CICD_ECS_CONTAINER)"
  ECS_TIMEOUT="$DEPLOY_TIMEOUT"
  ECS_WAIT="$DEPLOY_WAIT"
}

# deploy_image_resolve [IMAGE] : sets DEPLOY_IMAGE{,_REPOSITORY,_TAG}. Without
# IMAGE: the image published by `cicd publish ecr` in this pipeline, else
# <ECR registry>/<CICD_ECR_REPOSITORY or slug>:<DEPLOY_VERSION>.
deploy_image_resolve() {
  local image="${1:-}"
  if [[ -z "$image" ]]; then
    if state_read publish-ecr && [[ -n "${IMAGE_REPOSITORY:-}" ]]; then
      image="${IMAGE_REPOSITORY}:${DEPLOY_VERSION}"
    else
      aws_auth
      image="$(ecr_registry)/${CICD_ECR_REPOSITORY:-$CTX_REPO_SLUG}:${DEPLOY_VERSION}"
    fi
  fi
  validate_regex "--image" "$image" '^[a-z0-9.-]+(:[0-9]+)?/[a-z0-9._/-]+:[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$' 'registry/repository:tag'
  DEPLOY_IMAGE="$image"
  DEPLOY_IMAGE_REPOSITORY="${image%:*}"
  DEPLOY_IMAGE_TAG="${image##*:}"
  report_set image "$DEPLOY_IMAGE"
}

# --- EC2 (CodeDeploy) --------------------------------------------------------
readonly EC2_SPEC="application= deployment-group= bundle= s3-bucket= s3-prefix= s3-location= deployment-config= docker port= health-path= container= env-file="
ec2_params() {
  EC2_APPLICATION="$(opt application CICD_CODEDEPLOY_APPLICATION "$CTX_REPO_SLUG")"
  validate_name "--application" "$EC2_APPLICATION"
  EC2_DEPLOYMENT_GROUP="$(opt deployment-group CICD_CODEDEPLOY_GROUP "$CTX_ENVIRONMENT")"
  validate_name "--deployment-group" "$EC2_DEPLOYMENT_GROUP"
  EC2_BUNDLE="$(opt bundle CICD_CODEDEPLOY_BUNDLE)"
  if [[ -z "$EC2_BUNDLE" && -d "$CICD_ARTIFACTS_DIR" ]]; then
    EC2_BUNDLE="$(find "$(relpath "$CICD_ARTIFACTS_DIR")" -maxdepth 1 \( -name '*.zip' -o -name '*.tgz' -o -name '*.tar.gz' \) | sort | head -n1)"
  fi
  EC2_S3_BUCKET="$(opt s3-bucket CICD_CODEDEPLOY_BUCKET)"
  EC2_S3_PREFIX="$(opt s3-prefix CICD_CODEDEPLOY_PREFIX)"
  EC2_S3_LOCATION="$(opt s3-location CICD_CODEDEPLOY_S3_LOCATION)"
  EC2_DEPLOYMENT_CONFIG="$(opt deployment-config CICD_CODEDEPLOY_CONFIG)"
  EC2_TIMEOUT="$DEPLOY_TIMEOUT"
  EC2_WAIT="$DEPLOY_WAIT"
  # Docker container instead of a bundle (--image URI or --docker).
  EC2_DOCKER="$(opt_bool docker CICD_EC2_DOCKER false)"
  [[ -n "$(opt image CICD_DEPLOY_IMAGE)" ]] && EC2_DOCKER=true
  EC2_PORT="$(opt port CICD_EC2_PORT 80:8080)"
  validate_regex "--port / CICD_EC2_PORT" "$EC2_PORT" '^[0-9]{1,5}:[0-9]{1,5}$' 'HOST_PORT:CONTAINER_PORT'
  EC2_HEALTH_PATH="$(opt health-path CICD_EC2_HEALTH_PATH /health)"
  [[ -z "$EC2_HEALTH_PATH" ]] || validate_regex "--health-path / CICD_EC2_HEALTH_PATH" "$EC2_HEALTH_PATH" '^/[A-Za-z0-9._~/-]*$' 'a path such as /health'
  EC2_CONTAINER="$(opt container CICD_EC2_CONTAINER "$CTX_REPO_SLUG")"
  validate_regex "--container / CICD_EC2_CONTAINER" "$EC2_CONTAINER" '^[A-Za-z0-9][A-Za-z0-9_.-]{0,127}$' 'a container name'
  EC2_ENV_FILE="$(opt env-file CICD_EC2_ENV_FILE "/etc/${EC2_CONTAINER}.env")"
  validate_regex "--env-file / CICD_EC2_ENV_FILE" "$EC2_ENV_FILE" '^/[A-Za-z0-9._/-]+$' 'an absolute path on the instances'
}

# --- S3 static website -------------------------------------------------------
readonly S3_SPEC="bucket= prefix= source= distribution-id= invalidation-paths= releases-uri= delete cache-control-assets= cache-control-html= wait-invalidation"
s3_params() {
  S3_BUCKET="$(opt bucket CICD_S3_BUCKET)"
  require_value "--bucket / CICD_S3_BUCKET" "$S3_BUCKET"
  validate_regex "--bucket" "$S3_BUCKET" '^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$' 'an S3 bucket name'
  S3_PREFIX="$(opt prefix CICD_S3_PREFIX)"
  local default_source=dist
  [[ -d "$CICD_ARTIFACTS_DIR/static" ]] && default_source="$(relpath "$CICD_ARTIFACTS_DIR/static")"
  S3_SOURCE="$(opt source CICD_S3_SOURCE "$default_source")"
  S3_DISTRIBUTION_ID="$(opt distribution-id CICD_CLOUDFRONT_DISTRIBUTION_ID)"
  [[ -z "$S3_DISTRIBUTION_ID" ]] || validate_regex "--distribution-id" "$S3_DISTRIBUTION_ID" '^[A-Z0-9]{8,20}$' 'a CloudFront distribution ID'
  S3_INVALIDATION_PATHS="$(opt invalidation-paths CICD_CLOUDFRONT_INVALIDATION_PATHS '/*')"
  S3_RELEASES_URI="$(opt releases-uri CICD_S3_RELEASES_URI)"
  [[ -z "$S3_RELEASES_URI" ]] || validate_s3_uri "--releases-uri" "$S3_RELEASES_URI"
  S3_DELETE="$(opt_bool delete CICD_S3_DELETE true)"
  S3_CACHE_ASSETS="$(opt cache-control-assets CICD_S3_CACHE_CONTROL_ASSETS 'public, max-age=31536000, immutable')"
  S3_CACHE_HTML="$(opt cache-control-html CICD_S3_CACHE_CONTROL_HTML 'no-cache, no-store, must-revalidate')"
  S3_WAIT_INVALIDATION="$(opt_bool wait-invalidation CICD_CLOUDFRONT_WAIT false)"
}

# --- GitHub Pages ------------------------------------------------------------
readonly GITHUB_PAGES_SPEC="source= branch= prefix= cname="
github_pages_params() {
  local default_source=dist
  [[ -d "$CICD_ARTIFACTS_DIR/static" ]] && default_source="$(relpath "$CICD_ARTIFACTS_DIR/static")"
  PAGES_SOURCE="$(opt source CICD_PAGES_SOURCE "$default_source")"
  PAGES_BRANCH="$(opt branch CICD_PAGES_BRANCH gh-pages)"
  validate_regex "--branch / CICD_PAGES_BRANCH" "$PAGES_BRANCH" '^[A-Za-z0-9][A-Za-z0-9._/-]{0,99}$' 'a branch name'
  [[ "$PAGES_BRANCH" != *..* && "$PAGES_BRANCH" != *.lock && "$PAGES_BRANCH" != */ && "$PAGES_BRANCH" != *//* ]] \
    || die_usage "Invalid --branch '${PAGES_BRANCH}' (expected a branch name)"
  # The site replaces the content of the branch: never the branch of the code.
  if [[ "$PAGES_BRANCH" == "${CTX_BRANCH:-}" || "$PAGES_BRANCH" == "${CTX_DEFAULT_BRANCH:-}" \
        || ( -z "${CTX_DEFAULT_BRANCH:-}" && ( "$PAGES_BRANCH" == main || "$PAGES_BRANCH" == master ) ) ]]; then
    die_usage "--branch ${PAGES_BRANCH} is a branch of the code: GitHub Pages needs a branch of its own (default: gh-pages)."
  fi
  PAGES_PREFIX="$(opt prefix CICD_PAGES_PREFIX)"
  PAGES_PREFIX="${PAGES_PREFIX#/}"
  PAGES_PREFIX="${PAGES_PREFIX%/}"
  if [[ -n "$PAGES_PREFIX" ]]; then
    validate_regex "--prefix / CICD_PAGES_PREFIX" "$PAGES_PREFIX" '^[A-Za-z0-9_-][A-Za-z0-9._-]*(/[A-Za-z0-9_-][A-Za-z0-9._-]*)*$' 'a folder such as docs or apis/orders'
  fi
  PAGES_CNAME="$(opt cname CICD_PAGES_CNAME)"
  [[ -z "$PAGES_CNAME" ]] || validate_regex "--cname / CICD_PAGES_CNAME" "$PAGES_CNAME" '^([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}$' 'a domain name'
}

# --- Lambda ------------------------------------------------------------------
readonly LAMBDA_SPEC="function= alias= package= s3-bucket= s3-prefix="
lambda_params() {
  LAMBDA_FUNCTION="$(opt function CICD_LAMBDA_FUNCTION "$CTX_REPO_SLUG")"
  validate_regex "--function" "$LAMBDA_FUNCTION" '^([A-Za-z0-9_-]{1,64}|arn:aws[a-z-]*:lambda:[a-z0-9-]+:[0-9]{12}:function:[A-Za-z0-9_-]{1,64})$' 'a Lambda function name or ARN'
  LAMBDA_ALIAS="$(opt alias CICD_LAMBDA_ALIAS live)"
  validate_regex "--alias" "$LAMBDA_ALIAS" '^[A-Za-z_-][A-Za-z0-9_-]{0,127}$' 'a Lambda alias name (not only digits)'
  LAMBDA_PACKAGE="$(opt package CICD_LAMBDA_PACKAGE)"
  LAMBDA_S3_BUCKET="$(opt s3-bucket CICD_LAMBDA_S3_BUCKET)"
  [[ -z "$LAMBDA_S3_BUCKET" ]] || validate_regex "--s3-bucket" "$LAMBDA_S3_BUCKET" '^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$' 'an S3 bucket name'
  LAMBDA_S3_PREFIX="$(opt s3-prefix CICD_LAMBDA_S3_PREFIX "lambda/${CTX_REPO_SLUG}")"
  LAMBDA_TIMEOUT="$DEPLOY_TIMEOUT"
  LAMBDA_WAIT="$DEPLOY_WAIT"
}

# lambda_default_package : the deployment package in .cicd/artifacts: the first
# zip, else the only jar (Java functions can be deployed as a jar).
lambda_default_package() {
  local dir f
  [[ -d "$CICD_ARTIFACTS_DIR" ]] || return 0
  dir="$(relpath "$CICD_ARTIFACTS_DIR")"
  f="$(find "$dir" -maxdepth 1 -name '*.zip' | sort | head -n1)"
  if [[ -z "$f" ]]; then
    local -a jars=()
    mapfile -t jars < <(find "$dir" -maxdepth 1 -name '*.jar' | sort)
    (( ${#jars[@]} > 1 )) && die_usage "Several jars in ${dir}: choose one with --package / CICD_LAMBDA_PACKAGE."
    f="${jars[0]:-}"
  fi
  printf '%s' "$f"
}
