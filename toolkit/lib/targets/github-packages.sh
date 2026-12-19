# shellcheck shell=bash
# GitHub Packages (Maven, npm, NuGet) and GHCR: credentials and coordinates.
#
#   CICD_GITHUB_PACKAGES_TOKEN  token with packages: write (default: GITHUB_TOKEN;
#                               in a workflow, the github-packages-token input of
#                               the cicd action, the GITHUB_TOKEN of the job)
#   CICD_GITHUB_OWNER           owner of the packages (default: the owner of the
#                               repository)
#   CICD_GITHUB_REPOSITORY      owner/name of the Maven repository (default: the
#                               repository being built)

# github_packages_params : sets GITHUB_PACKAGES_{TOKEN,USER,OWNER,REPO}.
github_packages_params() {
  GITHUB_PACKAGES_TOKEN="${CICD_GITHUB_PACKAGES_TOKEN:-${GITHUB_TOKEN:-}}"
  require_value "CICD_GITHUB_PACKAGES_TOKEN (or GITHUB_TOKEN; the github-packages-token input of the cicd action)" "$GITHUB_PACKAGES_TOKEN"
  mask "$GITHUB_PACKAGES_TOKEN"
  GITHUB_PACKAGES_OWNER="${CICD_GITHUB_OWNER:-$CTX_OWNER}"
  require_value "CICD_GITHUB_OWNER (owner of the packages)" "$GITHUB_PACKAGES_OWNER"
  validate_regex "CICD_GITHUB_OWNER" "$GITHUB_PACKAGES_OWNER" '^[A-Za-z0-9][A-Za-z0-9-]{0,38}$' 'a GitHub user or organization'
  GITHUB_PACKAGES_REPO="${CICD_GITHUB_REPOSITORY:-$CTX_REPO}"
  validate_regex "CICD_GITHUB_REPOSITORY" "$GITHUB_PACKAGES_REPO" '^[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9._-]+$' 'owner/name of a GitHub repository'
  # Any user name works with a token; the actor keeps the audit trail readable.
  GITHUB_PACKAGES_USER="${GITHUB_ACTOR:-x-access-token}"
  export GITHUB_PACKAGES_TOKEN GITHUB_PACKAGES_USER GITHUB_PACKAGES_OWNER GITHUB_PACKAGES_REPO
}
