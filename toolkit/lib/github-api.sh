# shellcheck shell=bash
# -----------------------------------------------------------------------------
# github-api.sh - REST API of GitHub with curl, shared by the GitHub Releases
# target and the pull request operations. GITHUB_API_URL is honored, so GitHub
# Enterprise Server works. The token never appears in a command line: curl
# reads the Authorization header from a private file.
#
#   gh_api_init TOKEN                              credentials (once per operation)
#   gh_api METHOD URL [--json FILE | --upload FILE]
#                                                  status in GH_API_STATUS (000 when
#                                                  the request failed), body in the
#                                                  file GH_API_BODY
#   gh_api_pages URL                               every item of a paginated list
#   gh_api_download URL FILE                       content of a release asset
#   gh_api_fail ACTION [HINT]                      dies with the API message
# -----------------------------------------------------------------------------

[[ -n "${_CICD_GITHUB_API_LOADED:-}" ]] && return 0
_CICD_GITHUB_API_LOADED=1

GH_API_STATUS=""
GH_API_BODY=""
_GH_API_AUTH=""

gh_api_base() { printf '%s' "${GITHUB_API_URL:-https://api.github.com}"; }

gh_api_uri() { jq -rn --arg v "$1" '$v | @uri'; }

gh_api_init() {
  require_cmd curl
  require_cmd jq
  mask "$1"
  GH_API_BODY="$(tmp_file)"
  _GH_API_AUTH="$(tmp_file)"
  printf 'Authorization: Bearer %s\n' "$1" > "$_GH_API_AUTH"
}

gh_api() {
  local method="$1" url="$2"
  shift 2
  [[ -n "$_GH_API_AUTH" ]] || die "gh_api_init must be called before gh_api."
  local -a args=(-sS --retry 3 -X "$method" -o "$GH_API_BODY" -w '%{http_code}'
    -H "@${_GH_API_AUTH}" -H "Accept: application/vnd.github+json" -H "X-GitHub-Api-Version: 2022-11-28")
  case "${1:-}" in
    --json)   args+=(-H "Content-Type: application/json" --data-binary "@$2") ;;
    --upload) args+=(-H "Content-Type: application/octet-stream" --upload-file "$2") ;;
  esac
  log_debug "GitHub API: ${method} ${url}"
  : > "$GH_API_BODY"
  GH_API_STATUS="$(curl "${args[@]}" "$url")" || GH_API_STATUS=000
}

# gh_api_download URL FILE : the content of URL (e.g. the "url" of a release
# asset) in FILE, following the redirect to the storage of GitHub (curl does
# not send the Authorization header to another host). Status in GH_API_STATUS.
gh_api_download() {
  local url="$1" out="$2"
  [[ -n "$_GH_API_AUTH" ]] || die "gh_api_init must be called before gh_api_download."
  log_debug "GitHub API: GET ${url} (download)"
  GH_API_STATUS="$(curl -sS --retry 3 -L -o "$out" -w '%{http_code}' -H "@${_GH_API_AUTH}" \
    -H "Accept: application/octet-stream" -H "X-GitHub-Api-Version: 2022-11-28" "$url")" || GH_API_STATUS=000
  # The error message, if any, for gh_api_fail.
  [[ "$GH_API_STATUS" == 200 ]] || cp "$out" "$GH_API_BODY" 2>/dev/null || true
}

# gh_api_pages URL : prints every item of a paginated list (100 per page) as
# one compact JSON value per line. Returns 1 (status in GH_API_STATUS) when a
# page cannot be read.
gh_api_pages() {
  local url="$1" page=1 count sep='?'
  [[ "$url" == *\?* ]] && sep='&'
  while :; do
    gh_api GET "${url}${sep}per_page=100&page=${page}"
    [[ "$GH_API_STATUS" == 200 ]] || return 1
    jq -c '.[]' "$GH_API_BODY"
    count="$(jq 'length' "$GH_API_BODY")"
    (( count < 100 )) && return 0
    page=$((page + 1))
  done
}

# gh_api_message : the message (and errors) of the last answer, if any.
gh_api_message() {
  jq -r '[.message // empty, ((.errors // [])[] | if type == "object" then (.message // .code // empty) else . end)] | join(": ")' \
    "$GH_API_BODY" 2>/dev/null || true
}

# gh_api_fail ACTION [HINT] : dies with the status and the message returned by
# the API. HINT is added for 401, 403 and 404 (usually a missing permission).
gh_api_fail() {
  local msg hint=""
  msg="$(gh_api_message)"
  case "$GH_API_STATUS" in
    000) hint=" Could not reach $(gh_api_base)." ;;
    401|403|404) hint="${2:+ $2}" ;;
  esac
  die "${1} failed (HTTP ${GH_API_STATUS})${msg:+: ${msg}}.${hint}"
}
