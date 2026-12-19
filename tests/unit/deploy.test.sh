# shellcheck shell=bash
# Deploy and rollback targets with mocked AWS CLI, Helm and kubectl.

_node_project() {
  echo '{"name":"demo-app","version":"1.4.0"}' > package.json
  commit_all
  github_env 57
  aws_env
}

_mock_aws_basic() {
  mock aws '
case "$1 $2" in
  "sts get-caller-identity") echo "arn:aws:sts::123456789012:assumed-role/deploy/s" ;;
  *) : ;;
esac'
}

test_deploy_requires_environment() {
  _node_project
  _mock_aws_basic
  run_cicd deploy eks --cluster main
  assert_status 2
  assert_contains "$ERR" "CICD_ENVIRONMENT"
}

test_deploy_requires_oidc_token() {
  _node_project
  unset ACTIONS_ID_TOKEN_REQUEST_URL ACTIONS_ID_TOKEN_REQUEST_TOKEN
  _mock_aws_basic
  export CICD_ENVIRONMENT=staging
  run_cicd deploy ecs --cluster main --version 1.4.0
  assert_status 3
  assert_contains "$ERR" "id-token: write"
}

test_protected_environment_rejects_prerelease() {
  _node_project
  _mock_aws_basic
  export CICD_ENVIRONMENT=production
  run_cicd deploy eks --cluster main
  assert_status 3
  assert_contains "$ERR" "only release versions"
  assert_not_called "helm"
}

test_deploy_eks_helm_upgrade() {
  _node_project
  _mock_aws_basic
  mock kubectl
  mock helm 'case "$1" in version) echo v4.0.0 ;; history) echo "[{\"revision\":7}]" ;; esac'
  mkdir -p deploy
  echo "replicaCount: 2" > deploy/values.yaml
  echo "replicaCount: 3" > deploy/values-staging.yaml
  export CICD_ENVIRONMENT=staging CICD_EKS_CLUSTER=main
  run_cicd deploy eks --set ingress.enabled=true --timeout 5m
  assert_status 0
  assert_called "aws eks update-kubeconfig --name main --region eu-west-1"
  assert_called "helm upgrade --install demo-app"
  assert_called "--namespace demo-app"
  assert_called "--wait --rollback-on-failure"
  assert_called "-f deploy/values.yaml -f deploy/values-staging.yaml"
  assert_called "--set image.repository=123456789012.dkr.ecr.eu-west-1.amazonaws.com/demo-app"
  assert_called "--set image.tag=1.4.1-dev.57"
  assert_called "--set ingress.enabled=true"
  assert_called "--timeout 5m"
  local report
  report="$(ls .cicd/reports/*deploy-eks.json)"
  assert_eq "$(jq -r .status "$report")" "success"
  assert_eq "$(jq -r .details.helm_revision "$report")" "7"
  assert_eq "$(jq -r .environment "$report")" "staging"
}

test_deploy_eks_helm3_uses_atomic() {
  _node_project
  _mock_aws_basic
  mock kubectl
  mock helm 'case "$1" in version) echo v3.19.0 ;; history) echo "[{\"revision\":1}]" ;; esac'
  export CICD_ENVIRONMENT=dev
  run_cicd deploy eks --cluster main --version 1.0.0
  assert_status 0
  assert_called "--wait --atomic"
}

test_deploy_dry_run_does_not_call_helm_upgrade() {
  _node_project
  _mock_aws_basic
  mock kubectl
  mock helm 'case "$1" in version) echo v4.0.0 ;; esac'
  export CICD_ENVIRONMENT=dev
  run_cicd --dry-run deploy eks --cluster main --version 1.0.0
  assert_status 0
  assert_contains "$ERR" "[dry-run] helm upgrade --install"
  assert_not_called "helm upgrade"
}

test_deploy_ecs_registers_new_revision() {
  _node_project
  mock aws '
case "$1 $2" in
  "sts get-caller-identity") echo "arn:aws:sts::123456789012:assumed-role/deploy/s" ;;
  "ecs describe-services")
    if [[ "$*" == *PRIMARY* ]]; then
      printf "arn:aws:ecs:eu-west-1:123456789012:task-definition/demo:13\tCOMPLETED\t2\t2\n"
    else
      echo "arn:aws:ecs:eu-west-1:123456789012:task-definition/demo:12"
    fi ;;
  "ecs describe-task-definition")
    echo "{\"taskDefinition\":{\"taskDefinitionArn\":\"x\",\"revision\":12,\"status\":\"ACTIVE\",\"family\":\"demo\",\"containerDefinitions\":[{\"name\":\"app\",\"image\":\"old:1\"},{\"name\":\"sidecar\",\"image\":\"envoy:1\"}]},\"tags\":[{\"key\":\"team\",\"value\":\"web\"}]}" ;;
  "ecs register-task-definition")
    cp "${4#file://}" "$TEST_TMP/registered.json"
    echo "arn:aws:ecs:eu-west-1:123456789012:task-definition/demo:13" ;;
esac'
  export CICD_ENVIRONMENT=staging
  run_cicd deploy ecs --cluster main --container app --image 123456789012.dkr.ecr.eu-west-1.amazonaws.com/demo:2.0.0
  assert_status 0
  assert_eq "$(jq -r '.containerDefinitions[] | select(.name=="app") | .image' "$TEST_TMP/registered.json")" \
    "123456789012.dkr.ecr.eu-west-1.amazonaws.com/demo:2.0.0"
  assert_eq "$(jq -r '.containerDefinitions[] | select(.name=="sidecar") | .image' "$TEST_TMP/registered.json")" "envoy:1"
  assert_eq "$(jq -r '.revision // "removed"' "$TEST_TMP/registered.json")" "removed"
  assert_eq "$(jq -r '.tags[0].key' "$TEST_TMP/registered.json")" "team"
  assert_called "aws ecs update-service --cluster main --service demo-app --task-definition arn:aws:ecs:eu-west-1:123456789012:task-definition/demo:13"
}

test_deploy_ecs_unknown_container() {
  _node_project
  mock aws '
case "$1 $2" in
  "sts get-caller-identity") echo "arn:aws:sts::1:assumed-role/x/y" ;;
  "ecs describe-services") echo "arn:aws:ecs:eu-west-1:123456789012:task-definition/demo:12" ;;
  "ecs describe-task-definition") echo "{\"taskDefinition\":{\"containerDefinitions\":[{\"name\":\"a\"},{\"name\":\"b\"}]}}" ;;
esac'
  export CICD_ENVIRONMENT=staging
  run_cicd deploy ecs --cluster main --version 1.0.0
  assert_status 2
  assert_contains "$ERR" "Container 'demo-app' not found"
}

test_rollback_ecs_previous_revision() {
  _node_project
  mock aws '
case "$1 $2" in
  "sts get-caller-identity") echo "arn:aws:sts::1:assumed-role/x/y" ;;
  "ecs describe-services")
    if [[ "$*" == *PRIMARY* ]]; then printf "arn:aws:ecs:eu-west-1:1:task-definition/demo:11\tCOMPLETED\t1\t1\n"
    else echo "arn:aws:ecs:eu-west-1:1:task-definition/demo:13"; fi ;;
  "ecs list-task-definitions")
    printf "arn:aws:ecs:eu-west-1:1:task-definition/demo:14\tarn:aws:ecs:eu-west-1:1:task-definition/demo:13\tarn:aws:ecs:eu-west-1:1:task-definition/demo:11\n" ;;
esac'
  export CICD_ENVIRONMENT=staging
  run_cicd rollback ecs --cluster main
  assert_status 0
  assert_called "--task-definition arn:aws:ecs:eu-west-1:1:task-definition/demo:11"
}

test_deploy_s3_static_two_pass_and_invalidation() {
  _node_project
  mkdir -p .cicd/artifacts/static && echo "<html>" > .cicd/artifacts/static/index.html
  mock aws '
case "$1 $2" in
  "sts get-caller-identity") echo "arn:aws:sts::1:assumed-role/x/y" ;;
  "cloudfront create-invalidation") echo "I123" ;;
  "s3 cp") [[ "$4" == s3://* ]] && exit 1 || exit 0 ;;
esac'
  export CICD_ENVIRONMENT=staging
  run_cicd deploy s3 --bucket web-staging --distribution-id E2ABCDEF123 --releases-uri s3://web-releases/demo
  assert_status 0
  assert_called "aws s3 sync .cicd/artifacts/static s3://web-releases/demo/1.4.1-dev.57/"
  assert_called "aws s3 sync .cicd/artifacts/static s3://web-staging --only-show-errors --delete --exclude *.html --cache-control public, max-age=31536000, immutable"
  assert_called "--exclude * --include *.html --cache-control no-cache, no-store, must-revalidate"
  assert_called "aws cloudfront create-invalidation --distribution-id E2ABCDEF123 --paths /*"
  assert_called "s3://web-releases/demo/HISTORY"
}

test_rollback_s3_picks_previous_version() {
  _node_project
  mock aws '
case "$1 $2" in
  "sts get-caller-identity") echo "arn:aws:sts::1:assumed-role/x/y" ;;
  "s3 cp")
    if [[ "$4" == *HISTORY && "$5" != s3://* ]]; then
      printf "1.0.0\tt\tc\t1\n1.1.0\tt\tc\t2\n1.2.0\tt\tc\t3\n" > "$5"
    fi ;;
esac'
  export CICD_ENVIRONMENT=staging
  run_cicd rollback s3 --bucket web-staging --releases-uri s3://web-releases/demo
  assert_status 0
  assert_called "aws s3 sync s3://web-releases/demo/1.1.0/ s3://web-staging"
}

test_deploy_ec2_codedeploy() {
  _node_project
  mkdir -p .cicd/artifacts && echo zip > .cicd/artifacts/demo-app-1.0.0.zip
  mock aws '
case "$1 $2" in
  "sts get-caller-identity") echo "arn:aws:sts::1:assumed-role/x/y" ;;
  "deploy create-deployment") echo "d-ABC123" ;;
  "deploy get-deployment") echo "Succeeded" ;;
esac'
  export CICD_ENVIRONMENT=staging CICD_CODEDEPLOY_BUCKET=deploy-bundles
  run_cicd deploy ec2 --version 1.0.0
  assert_status 0
  assert_called "aws s3 cp --only-show-errors .cicd/artifacts/demo-app-1.0.0.zip s3://deploy-bundles/demo-app/1.0.0/demo-app-1.0.0.zip"
  assert_called "aws deploy create-deployment --application-name demo-app --deployment-group-name staging"
  assert_called '"bundleType":"zip"'
  assert_called "aws deploy get-deployment --deployment-id d-ABC123"
}

test_deploy_ec2_docker_image_generates_the_bundle() {
  _node_project
  mock aws '
case "$1 $2" in
  "sts get-caller-identity") echo "arn:aws:sts::1:assumed-role/x/y" ;;
  "s3 cp") cp "$4" "$TEST_TMP/bundle.zip" ;;
  "deploy create-deployment") echo "d-DOCKER1" ;;
  "deploy get-deployment") echo "Succeeded" ;;
esac'
  export CICD_ENVIRONMENT=staging CICD_CODEDEPLOY_BUCKET=deploy-bundles
  local image=123456789012.dkr.ecr.eu-west-1.amazonaws.com/demo-app:1.4.1
  run_cicd deploy ec2 --image "$image" --port 8081:8080
  assert_status 0
  assert_called "s3://deploy-bundles/demo-app/1.4.1/demo-app-1.4.1-docker.zip"
  assert_called '"bundleType":"zip"'
  mkdir -p "$TEST_TMP/bundle" && (cd "$TEST_TMP/bundle" && unzip -q "$TEST_TMP/bundle.zip")
  assert_contains "$(cat "$TEST_TMP/bundle/appspec.yml")" "location: scripts/start.sh"
  assert_contains "$(cat "$TEST_TMP/bundle/appspec.yml")" "location: scripts/validate.sh"
  # shellcheck disable=SC1091
  ( . "$TEST_TMP/bundle/scripts/cicd-env.sh"
    assert_eq "$CICD_IMAGE $CICD_VERSION $CICD_CONTAINER $CICD_PORTS $CICD_HEALTH_PATH" "$image 1.4.1 demo-app 8081:8080 /health"
    assert_eq "$CICD_ECR_REGISTRY $CICD_ECR_REGION $CICD_ENV_FILE" "123456789012.dkr.ecr.eu-west-1.amazonaws.com eu-west-1 /etc/demo-app.env" )
  bash -n "$TEST_TMP/bundle/scripts/start.sh" || fail "start.sh has syntax errors"
  bash -n "$TEST_TMP/bundle/scripts/validate.sh" || fail "validate.sh has syntax errors"
  [[ -x "$TEST_TMP/bundle/scripts/start.sh" ]] || fail "start.sh is not executable"
}

test_deploy_ec2_docker_runs_the_image_of_the_pipeline() {
  _node_project
  mock aws '
case "$1 $2" in
  "sts get-caller-identity") echo "arn:aws:sts::123456789012:assumed-role/x/y" ;;
  "s3 cp") cp "$4" "$TEST_TMP/bundle.zip" ;;
  "deploy create-deployment") echo "d-DOCKER2" ;;
  "deploy get-deployment") echo "Succeeded" ;;
esac'
  printf 'IMAGE_REPOSITORY=ghcr.io/eagerminds/demo-app\n' > .cicd/publish-ecr.env 2>/dev/null || { mkdir -p .cicd && printf 'IMAGE_REPOSITORY=ghcr.io/eagerminds/demo-app\n' > .cicd/publish-ecr.env; }
  export CICD_ENVIRONMENT=staging CICD_CODEDEPLOY_BUCKET=deploy-bundles
  run_cicd deploy ec2 --docker --version 1.4.1 --health-path ""
  assert_status 0
  mkdir -p "$TEST_TMP/bundle" && (cd "$TEST_TMP/bundle" && unzip -q "$TEST_TMP/bundle.zip")
  # shellcheck disable=SC1091
  ( . "$TEST_TMP/bundle/scripts/cicd-env.sh"
    assert_eq "$CICD_IMAGE|$CICD_HEALTH_PATH|$CICD_ECR_REGISTRY" "ghcr.io/eagerminds/demo-app:1.4.1||" )
  run_cicd deploy ec2 --docker --version 1.4.1 --s3-location s3://deploy-bundles/x.zip
  assert_status 2
}

test_deploy_ec2_failure_exit_code() {
  _node_project
  mkdir -p .cicd/artifacts && echo zip > .cicd/artifacts/app.zip
  mock aws '
case "$1 $2" in
  "sts get-caller-identity") echo "arn:aws:sts::1:assumed-role/x/y" ;;
  "deploy create-deployment") echo "d-FAIL" ;;
  "deploy get-deployment") [[ "$*" == *errorInformation* ]] && echo "ScriptFailed" || echo "Failed" ;;
esac'
  export CICD_ENVIRONMENT=staging CICD_CODEDEPLOY_BUCKET=deploy-bundles
  run_cicd deploy ec2 --version 1.0.0
  assert_status 1
  assert_contains "$ERR" "CodeDeploy deployment d-FAIL failed"
  assert_eq "$(jq -r .status .cicd/reports/*deploy-ec2.json)" "failure"
}

# --- Lambda ---------------------------------------------------------------------
# _mock_aws_lambda PACKAGE_TYPE ALIAS_VERSION : function with an alias "live".
_mock_aws_lambda() {
  mock aws "
case \"\$1 \$2\" in
  \"sts get-caller-identity\") echo arn:aws:sts::123456789012:assumed-role/deploy/s ;;
  \"lambda get-function-configuration\")
    case \"\$*\" in
      *PackageType*) echo $1 ;;
      *LastUpdateStatus*) echo Successful ;;
      *State*) echo Active ;;
      *Description*) echo '1.3.0 build 50 commit abc1234' ;;
    esac ;;
  \"lambda get-alias\") [[ -n '$2' ]] || exit 255; echo $2 ;;
  \"lambda publish-version\") echo 8 ;;
  \"lambda list-versions-by-function\")
    if [[ \"\$*\" == *starts_with* ]]; then printf '3\t5\n'; else printf '\$LATEST\t3\t5\t6\t7\n'; fi ;;
esac"
}

test_deploy_lambda_zip_publishes_version_and_moves_alias() {
  _node_project
  _mock_aws_lambda Zip 7
  mkdir -p .cicd/artifacts && echo jar > .cicd/artifacts/orders-1.4.0.jar
  export CICD_ENVIRONMENT=staging
  run_cicd deploy lambda --function orders --version 1.4.0
  assert_status 0
  assert_called "aws lambda update-function-code --function-name orders --zip-file fileb://.cicd/artifacts/orders-1.4.0.jar"
  assert_called "aws lambda publish-version --function-name orders --description 1.4.0 build 57 commit"
  assert_called "aws lambda update-alias --function-name orders --name live --function-version 8 --description 1.4.0"
  assert_eq "$(jq -r .details.previous_function_version .cicd/reports/*deploy-lambda.json)" "7"
  assert_eq "$(jq -r .details.function_version .cicd/reports/*deploy-lambda.json)" "8"
}

test_deploy_lambda_image_function() {
  _node_project
  _mock_aws_lambda Image 7
  export CICD_ENVIRONMENT=staging
  run_cicd deploy lambda --function orders --image 123456789012.dkr.ecr.eu-west-1.amazonaws.com/orders:2.0.0
  assert_status 0
  assert_called "aws lambda update-function-code --function-name orders --image-uri 123456789012.dkr.ecr.eu-west-1.amazonaws.com/orders:2.0.0"
  assert_called "--description 2.0.0 build 57"
}

test_deploy_lambda_creates_missing_alias_and_uploads_to_s3() {
  _node_project
  _mock_aws_lambda Zip ""
  mkdir -p .cicd/artifacts && echo zip > .cicd/artifacts/orders.zip
  export CICD_ENVIRONMENT=staging
  run_cicd deploy lambda --function orders --version 1.4.0 --s3-bucket my-artifacts
  assert_status 0
  assert_called "aws s3 cp --only-show-errors .cicd/artifacts/orders.zip s3://my-artifacts/lambda/demo-app/1.4.0/orders.zip"
  assert_called "--s3-bucket my-artifacts --s3-key lambda/demo-app/1.4.0/orders.zip"
  assert_called "aws lambda create-alias --function-name orders --name live --function-version 8"
}

test_deploy_lambda_requires_a_package() {
  _node_project
  _mock_aws_lambda Zip 7
  export CICD_ENVIRONMENT=staging
  run_cicd deploy lambda --function orders --version 1.4.0
  assert_status 3
  assert_contains "$ERR" "cicd package"
  assert_not_called "update-function-code"
}

test_rollback_lambda_previous_version() {
  _node_project
  _mock_aws_lambda Zip 7
  export CICD_ENVIRONMENT=staging
  run_cicd rollback lambda --function orders
  assert_status 0
  assert_called "aws lambda update-alias --function-name orders --name live --function-version 6"
}

test_rollback_lambda_to_application_version() {
  _node_project
  _mock_aws_lambda Zip 7
  export CICD_ENVIRONMENT=staging
  run_cicd rollback lambda --function orders --to 1.3.0
  assert_status 0
  assert_called "starts_with(Description, '1.3.0 ')"
  assert_called "aws lambda update-alias --function-name orders --name live --function-version 5 --description rollback: 1.3.0"
}
