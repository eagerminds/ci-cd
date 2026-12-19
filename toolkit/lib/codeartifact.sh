# shellcheck shell=bash
# -----------------------------------------------------------------------------
# codeartifact.sh - AWS CodeArtifact authentication.
#
#   CICD_CODEARTIFACT_DOMAIN        domain name                     (required)
#   CICD_CODEARTIFACT_DOMAIN_OWNER  account owning the domain       (default: current account)
#   CICD_CODEARTIFACT_REPOSITORY    repository used to RESOLVE dependencies
#
# When domain + repository are defined, build/test/package/sonar configure the
# package manager to resolve private dependencies from CodeArtifact
# (disable with CICD_CODEARTIFACT_RESOLVE=false).
# -----------------------------------------------------------------------------

[[ -n "${_CICD_CA_LOADED:-}" ]] && return 0
_CICD_CA_LOADED=1

ca_domain_owner() { printf '%s' "${CICD_CODEARTIFACT_DOMAIN_OWNER:-$(aws_account_id)}"; }

# ca_token : exports CODEARTIFACT_AUTH_TOKEN (masked).
ca_token() {
  [[ -n "${CODEARTIFACT_AUTH_TOKEN:-}" ]] && return 0
  local domain="${CICD_CODEARTIFACT_DOMAIN:-}"
  require_value "CICD_CODEARTIFACT_DOMAIN" "$domain"
  aws_auth
  CODEARTIFACT_AUTH_TOKEN="$(aws codeartifact get-authorization-token \
    --domain "$domain" --domain-owner "$(ca_domain_owner)" \
    --duration-seconds "${CICD_CODEARTIFACT_TOKEN_DURATION:-3600}" \
    --query authorizationToken --output text)"
  mask "$CODEARTIFACT_AUTH_TOKEN"
  export CODEARTIFACT_AUTH_TOKEN
}

# ca_endpoint FORMAT REPOSITORY : repository endpoint URL.
ca_endpoint() {
  aws codeartifact get-repository-endpoint \
    --domain "$CICD_CODEARTIFACT_DOMAIN" --domain-owner "$(ca_domain_owner)" \
    --repository "$2" --format "$1" --query repositoryEndpoint --output text
}

# ca_resolution_enabled : true when dependency resolution must use CodeArtifact.
ca_resolution_enabled() {
  [[ -n "${CICD_CODEARTIFACT_DOMAIN:-}" && -n "${CICD_CODEARTIFACT_REPOSITORY:-}" ]] \
    && is_true "${CICD_CODEARTIFACT_RESOLVE:-true}"
}

# ca_login_tool TOOL REPOSITORY : `aws codeartifact login` (npm, dotnet...).
ca_login_tool() {
  local tool="$1" repo="$2"
  aws_auth
  local -a extra=()
  [[ "$tool" == npm && -n "${CICD_CODEARTIFACT_NPM_SCOPE:-}" ]] && extra=(--namespace "$CICD_CODEARTIFACT_NPM_SCOPE")
  run aws codeartifact login --tool "$tool" --domain "$CICD_CODEARTIFACT_DOMAIN" \
    --domain-owner "$(ca_domain_owner)" --repository "$repo" "${extra[@]}" >&2
}

# ca_publish_generic FILE PACKAGE VERSION REPOSITORY
ca_publish_generic() {
  local file="$1" package="$2" version="$3" repo="$4" sha
  validate_file "artifact" "$file"
  sha="$( (sha256sum "$file" 2>/dev/null || shasum -a 256 "$file") | awk '{print $1}')"
  run_mut aws codeartifact publish-package-version \
    --domain "$CICD_CODEARTIFACT_DOMAIN" --domain-owner "$(ca_domain_owner)" \
    --repository "$repo" --format generic \
    --namespace "${CICD_CODEARTIFACT_NAMESPACE:-${CTX_OWNER:-default}}" \
    --package "$package" --package-version "$version" \
    --asset-content "$file" --asset-name "$(basename "$file")" --asset-sha256 "$sha" >&2
}
