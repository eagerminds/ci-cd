# shellcheck shell=bash
# -----------------------------------------------------------------------------
# aws.sh - AWS authentication and shared helpers.
#
# Preferred: OpenID Connect. Define CICD_AWS_ROLE_ARN (one role per purpose
# and environment) and let the CI provide an OIDC token (GitHub Actions:
# `permissions: id-token: write` on the job). No long-lived keys in the CI.
#
# Also accepted: temporary credentials already in the environment
# (AWS_SESSION_TOKEN, e.g. from aws-actions/configure-aws-credentials), an
# AWS_PROFILE (locally) and, discouraged, static AWS_ACCESS_KEY_ID /
# AWS_SECRET_ACCESS_KEY, optionally assuming CICD_AWS_ROLE_ARN.
# -----------------------------------------------------------------------------

[[ -n "${_CICD_AWS_LOADED:-}" ]] && return 0
_CICD_AWS_LOADED=1

_aws_session_name() {
  local n="${CTX_PROVIDER:-local}-${CTX_REPO_SLUG}-${CTX_BUILD_NUMBER}"
  n="${n//[^A-Za-z0-9+=,.@_-]/-}"
  printf '%s' "${n:0:64}"
}

# aws_auth : configure credentials for the AWS CLI (idempotent).
aws_auth() {
  [[ -n "${_CICD_AWS_READY:-}" ]] && return 0
  require_cmd aws "Use a cicd runner image."

  local region="${CICD_AWS_REGION:-${AWS_REGION:-${AWS_DEFAULT_REGION:-}}}"
  require_value "CICD_AWS_REGION (or AWS_REGION)" "$region"
  validate_regex "CICD_AWS_REGION" "$region" '^[a-z]{2}(-[a-z]+)+-[0-9]$' 'an AWS region such as eu-west-1'
  export AWS_REGION="$region" AWS_DEFAULT_REGION="$region"
  export AWS_PAGER="" AWS_RETRY_MODE="${AWS_RETRY_MODE:-standard}" AWS_MAX_ATTEMPTS="${AWS_MAX_ATTEMPTS:-5}"

  local role="${CICD_AWS_ROLE_ARN:-}"
  [[ -n "$role" ]] && validate_regex "CICD_AWS_ROLE_ARN" "$role" '^arn:aws[a-z-]*:iam::[0-9]{12}:role/.+$' 'an IAM role ARN'

  local oidc_token=""
  if [[ -n "$role" ]]; then oidc_token="$(provider_call oidc_token sts.amazonaws.com || true)"; fi

  if [[ -n "$role" && -n "$oidc_token" ]]; then
    local token_file
    token_file="$(tmp_file .jwt)"
    printf '%s' "$oidc_token" > "$token_file"
    export AWS_WEB_IDENTITY_TOKEN_FILE="$token_file" AWS_ROLE_ARN="$role"
    export AWS_ROLE_SESSION_NAME
    AWS_ROLE_SESSION_NAME="$(_aws_session_name)"
    unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN AWS_PROFILE
    log_info "AWS auth: OIDC web identity -> ${role}"
  elif [[ -n "$role" && -n "${AWS_ACCESS_KEY_ID:-}${AWS_PROFILE:-}" ]]; then
    if [[ -z "${AWS_SESSION_TOKEN:-}" && -z "${AWS_PROFILE:-}" ]]; then
      log_warn "AWS auth: static access keys used to assume ${role}. Prefer OIDC. $(provider_call oidc_hint)"
    fi
    mask "${AWS_SECRET_ACCESS_KEY:-}" "${AWS_SESSION_TOKEN:-}"
    local creds
    creds="$(aws sts assume-role --role-arn "$role" --role-session-name "$(_aws_session_name)" \
      --query 'Credentials.[AccessKeyId,SecretAccessKey,SessionToken]' --output text)"
    read -r AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN <<< "$creds"
    mask "$AWS_SECRET_ACCESS_KEY" "$AWS_SESSION_TOKEN"
    unset AWS_PROFILE
    export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN
    log_info "AWS auth: assumed ${role}"
  elif [[ -n "$role" ]]; then
    die_pre "CICD_AWS_ROLE_ARN is set but no OIDC token or AWS credentials are available. $(provider_call oidc_hint)"
  elif [[ -n "${AWS_SESSION_TOKEN:-}" ]]; then
    mask "${AWS_SECRET_ACCESS_KEY:-}" "$AWS_SESSION_TOKEN"
    log_info "AWS auth: temporary credentials from the environment"
  elif [[ -n "${AWS_ACCESS_KEY_ID:-}" ]]; then
    mask "${AWS_SECRET_ACCESS_KEY:-}"
    log_warn "AWS auth: static access keys in use. Prefer OIDC with CICD_AWS_ROLE_ARN."
  elif [[ -n "${AWS_PROFILE:-}" ]]; then
    log_info "AWS auth: profile ${AWS_PROFILE}"
  else
    die_pre "No AWS credentials. Set CICD_AWS_ROLE_ARN (variable of the repository or environment). $(provider_call oidc_hint)"
  fi

  local identity
  identity="$(aws sts get-caller-identity --query Arn --output text)" \
    || die_pre "AWS authentication failed (check the role trust policy for this repository/environment)."
  log_info "AWS identity: ${identity} (${AWS_REGION})"
  report_set aws_identity "$identity"
  _CICD_AWS_READY=1
}

aws_account_id() {
  if [[ -z "${_CICD_AWS_ACCOUNT:-}" ]]; then
    _CICD_AWS_ACCOUNT="${CICD_AWS_ACCOUNT_ID:-$(aws sts get-caller-identity --query Account --output text)}"
  fi
  printf '%s' "$_CICD_AWS_ACCOUNT"
}

# ecr_registry : CICD_ECR_REGISTRY or <account>.dkr.ecr.<region>.amazonaws.com
ecr_registry() {
  if [[ -n "${CICD_ECR_REGISTRY:-}" ]]; then
    printf '%s' "$CICD_ECR_REGISTRY"
  else
    printf '%s.dkr.ecr.%s.amazonaws.com' "$(aws_account_id)" "$AWS_REGION"
  fi
}

# ecr_login [REGISTRY]
ecr_login() {
  local registry="${1:-$(ecr_registry)}" region
  region="$(sed -nE 's/^[0-9]{12}\.dkr\.ecr\.([a-z0-9-]+)\.amazonaws\.com.*/\1/p' <<< "$registry")"
  region="${region:-$AWS_REGION}"
  log_info "Logging in to ECR registry ${registry}"
  aws ecr get-login-password --region "$region" | docker login --username AWS --password-stdin "$registry" >/dev/null
}

# docker_require : a Docker engine must be reachable (the socket of the
# machine mounted in the runner container; the cicd action mounts it).
docker_require() {
  require_cmd docker "Use a cicd runner image (they bring the Docker CLI)."
  docker info >/dev/null 2>&1 || die_pre "Docker engine not reachable. Mount the socket of the machine in the container (-v /var/run/docker.sock:/var/run/docker.sock); the eagerminds/ci-cd/actions/cicd action does it."
}
