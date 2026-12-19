# shellcheck shell=bash
# Node.js adapter (package.json): Node backends, Angular, React, Vue, libraries.
# Package manager auto-detected from the lockfile (npm, yarn, pnpm). A package
# of a workspace without a lockfile of its own installs from the lockfile of the
# workspace root (an ancestor, up to the repository root, that declares
# workspaces).
#   CICD_NODE_BUILD_SCRIPT   script used by build/package   (default: build)
#   CICD_NODE_TEST_SCRIPT    script used by test            (default: test:ci, else test)
#   CICD_STATIC_DIR          static output directory        (default: auto-detected)
#   CICD_NODE_PUBLISH_DIR    directory published instead of the project, built by the build
#                            script if missing (e.g. dist of an Angular library: ng-packagr)
#
# Workspaces: at the root of a workspace (workspaces in package.json, or
# pnpm-workspace.yaml), the packages share the version of the root package.json
# (lockstep): setting it sets every package and the ranges between them, and
# publish publishes every package that is not private, in the order of their
# dependencies. Workspace globs: plain directories and dir/* patterns.

tech_node_detect() { [[ -f package.json ]]; }
tech_node_version_source() { echo descriptor; }
tech_node_dev_suffix() { echo ""; }

_node_lockfile() {
  [[ -f "$1/package-lock.json" || -f "$1/npm-shrinkwrap.json" || -f "$1/yarn.lock" || -f "$1/pnpm-lock.yaml" ]]
}

_node_declares_workspaces() {
  [[ -f "$1/pnpm-workspace.yaml" ]] || jq -e '.workspaces != null' "$1/package.json" >/dev/null 2>&1
}

# _node_root : directory whose lockfile installs the project: the project
# itself, or the root of the workspace it belongs to. A workspace above the
# project that does not list it (a package generated in its build/, say) is not
# its root.
_node_root() {
  local d="$PWD" root="${CTX_ROOT:-$PWD}"
  if _node_lockfile "$d"; then printf '%s' "$d"; return; fi
  while [[ "$d" == "$root"/* ]]; do
    d="$(dirname "$d")"
    if _node_lockfile "$d" && _node_declares_workspaces "$d" && _node_ws_member "$d"; then printf '%s' "$d"; return; fi
  done
  printf '%s' "$PWD"
}

# _node_ws_member ROOT : whether the project (PWD) is a package of the
# workspace rooted in ROOT (its workspaces or pnpm-workspace.yaml).
_node_ws_member() {
  local rel="${PWD#"$1"/}" pattern dir
  while IFS= read -r dir; do
    dir="${dir#./}"
    [[ "${dir%/}" == "$rel" ]] && return 0
  done < <(
    cd "$1" || exit 0
    while IFS= read -r pattern; do
      [[ -n "$pattern" && "$pattern" != !* ]] || continue
      # shellcheck disable=SC2086 # the pattern is a glob
      printf '%s\n' $pattern
    done < <(_node_ws_patterns)
  )
  return 1
}

# _node_pm [ROOT] : package manager of the lockfile in ROOT (default: _node_root).
_node_pm() {
  local root="${1:-$(_node_root)}"
  if [[ -f "$root/pnpm-lock.yaml" ]]; then echo pnpm
  elif [[ -f "$root/yarn.lock" ]]; then echo yarn
  else echo npm
  fi
}

_node_has_script() { jq -e --arg s "$1" '.scripts[$s] != null' package.json >/dev/null 2>&1; }

_node_install() {
  local pm root
  require_cmd node
  require_cmd jq
  root="$(_node_root)"
  pm="$(_node_pm "$root")"
  _node_do_install() {
    case "$pm" in
      npm)
        if [[ -f package-lock.json || -f npm-shrinkwrap.json ]]; then run npm ci --no-audit --no-fund
        else log_warn "No package-lock.json: using 'npm install' (non-reproducible)"; run npm install --no-audit --no-fund
        fi ;;
      yarn)
        if [[ "$(yarn --version)" == 1.* ]]; then run yarn install --frozen-lockfile --non-interactive
        else run yarn install --immutable
        fi ;;
      pnpm) run pnpm install --frozen-lockfile ;;
    esac
  }
  if [[ "$root" == "$PWD" ]]; then
    install_once "node-$(file_hash package.json package-lock.json yarn.lock pnpm-lock.yaml)" _node_do_install
    return
  fi
  # Workspace: one install at the root (its state directory remembers it for
  # the other packages of the workspace built in the same step).
  log_info "Package of the workspace in ${root}: installing from its lockfile"
  (
    cd "$root" || exit 1
    CICD_STATE_DIR="$root/.cicd" install_once "node-$(file_hash package.json package-lock.json yarn.lock pnpm-lock.yaml)" _node_do_install
  )
}

_node_run_script() {
  local script="$1"
  shift
  local pm
  pm="$(_node_pm)"
  if [[ "$pm" == npm ]]; then run npm run "$script" ${1:+--} "$@"
  else run "$pm" run "$script" "$@"
  fi
}

tech_node_ca_resolution() {
  local url scope="${CICD_CODEARTIFACT_NPM_SCOPE:-}" npmrc host
  ca_token
  url="$(ca_endpoint npm "$CICD_CODEARTIFACT_REPOSITORY")"
  host="${url#https:}"
  npmrc="$(tmp_file .npmrc)"
  {
    if [[ -n "$scope" ]]; then echo "${scope}:registry=${url}"; else echo "registry=${url}"; fi
    # shellcheck disable=SC2016
    printf '%s:_authToken=${CODEARTIFACT_AUTH_TOKEN}\n' "$host"
    echo "${host}:always-auth=true"
  } > "$npmrc"
  export NPM_CONFIG_USERCONFIG="$npmrc"
  # Yarn Berry
  export YARN_NPM_REGISTRY_SERVER="$url" YARN_NPM_AUTH_TOKEN="$CODEARTIFACT_AUTH_TOKEN" YARN_NPM_ALWAYS_AUTH=true
}

tech_node_version_get() { jq -r '.version // empty' package.json; }

tech_node_version_set() {
  if _node_declares_workspaces "$PWD"; then
    _node_ws_set_version "$1"
    return
  fi
  if has_cmd npm; then
    run npm version "$1" --no-git-tag-version --allow-same-version >&2
  else
    local tmp
    tmp="$(tmp_file)"
    jq --arg v "$1" '.version = $v' package.json > "$tmp" && cat "$tmp" > package.json
  fi
}

# --- workspaces (lockstep versions) -------------------------------------------

# _node_ws_patterns : the workspace globs of the project (package.json
# workspaces of npm and yarn, or pnpm-workspace.yaml).
_node_ws_patterns() {
  if [[ -f pnpm-workspace.yaml ]]; then
    # The items of the top-level packages: list.
    awk '/^[^[:space:]#]/ { in_packages = ($0 ~ /^packages:/); next }
      in_packages && /^[[:space:]]*-/ { sub(/^[[:space:]]*-[[:space:]]*/, ""); sub(/[[:space:]]*#.*$/, ""); gsub(/["\047]/, ""); print }' pnpm-workspace.yaml
  else
    jq -r '(.workspaces | if type == "object" then .packages else . end) // [] | .[]' package.json
  fi
}

# _node_ws_deps DIR : the dependencies of the package in DIR (any kind but dev).
_node_ws_deps() {
  jq -r '[.dependencies, .peerDependencies, .optionalDependencies] | map(select(. != null) | keys) | add // [] | .[]' "$1/package.json"
}

# _node_ws_dirs : the packages of the workspace rooted here, the packages they
# depend on first.
_node_ws_dirs() {
  local pattern dir name dep ready progress=true
  local -a dirs=() ordered=()
  local -A dir_of=() placed=()
  while IFS= read -r pattern; do
    [[ -n "$pattern" && "$pattern" != !* ]] || continue
    # shellcheck disable=SC2086 # the pattern is a glob
    for dir in $pattern; do
      dir="${dir%/}"
      [[ -f "$dir/package.json" ]] && dirs+=("$dir")
    done
  done < <(_node_ws_patterns)
  for dir in "${dirs[@]}"; do
    name="$(jq -r '.name // empty' "$dir/package.json")"
    [[ -z "$name" ]] || dir_of["$name"]="$dir"
  done
  while ((${#ordered[@]} < ${#dirs[@]})) && [[ "$progress" == true ]]; do
    progress=false
    for dir in "${dirs[@]}"; do
      [[ -z "${placed[$dir]:-}" ]] || continue
      ready=true
      while IFS= read -r dep; do
        if [[ -n "$dep" && -n "${dir_of[$dep]:-}" && "${dir_of[$dep]}" != "$dir" && -z "${placed[${dir_of[$dep]}]:-}" ]]; then
          ready=false
          break
        fi
      done < <(_node_ws_deps "$dir")
      if [[ "$ready" == true ]]; then
        ordered+=("$dir")
        placed["$dir"]=1
        progress=true
      fi
    done
  done
  # A cycle: the rest in the order of the globs.
  for dir in "${dirs[@]}"; do
    [[ -n "${placed[$dir]:-}" ]] || ordered+=("$dir")
  done
  ((${#ordered[@]} == 0)) || printf '%s\n' "${ordered[@]}"
}

# _node_ws_set_version VERSION : VERSION in the root and in every package of the
# workspace, and in the ranges between them: a final version keeps the operator
# of each range (^2.0.0 -> ^3.0.0), a pre-release is exact (a range would not
# match it). workspace:, file: and link: references are left as they are. In a
# release, the lockfile follows.
_node_ws_set_version() {
  local version="$1" dir names tmp
  local -a dirs=()
  mapfile -t dirs < <(_node_ws_dirs)
  names="$(for dir in "${dirs[@]}"; do jq -r '.name // empty' "$dir/package.json"; done | jq -R . | jq -sc .)"
  tmp="$(tmp_file)"
  for dir in . "${dirs[@]}"; do
    jq --arg v "$version" --argjson names "$names" '
      .version = $v
      | reduce ("dependencies", "peerDependencies", "optionalDependencies", "devDependencies") as $k (.;
          if .[$k] then
            .[$k] |= with_entries(
              if (.key as $n | $names | index($n)) and (.value | test("^(workspace:|file:|link:)") | not) then
                .value = (if ($v | test("-")) then $v else ((.value | capture("^(?<op>[~^]|>=)?").op // "") + $v) end)
              else . end)
          else . end)' "$dir/package.json" > "$tmp"
    cat "$tmp" > "$dir/package.json"
  done
  log_info "Version ${version} in the workspace: ${dirs[*]:-no packages}"
  if [[ "${CICD_OP:-}" == release ]]; then
    case "$(_node_pm "$PWD")" in
      npm) [[ ! -f package-lock.json ]] || run npm install --package-lock-only --ignore-scripts --no-audit --no-fund >&2 ;;
      pnpm) run pnpm install --lockfile-only --ignore-scripts >&2 ;;
      yarn) log_warn "Update yarn.lock with the new versions of the workspace before the next build." ;;
    esac
  fi
}

tech_node_build() {
  _node_install
  local script="${CICD_NODE_BUILD_SCRIPT:-build}"
  if _node_has_script "$script"; then _node_run_script "$script" "$@"
  else log_warn "package.json has no '${script}' script: nothing to compile"
  fi
}

tech_node_test() {
  _node_install
  # Headless Chromium for Karma/Angular in the node *-browsers images.
  if [[ -z "${CHROME_BIN:-}" && -x /usr/bin/chromium ]]; then export CHROME_BIN=/usr/bin/chromium; fi
  local script="${CICD_NODE_TEST_SCRIPT:-}"
  if [[ -z "$script" ]]; then
    if _node_has_script "test:ci"; then script="test:ci"; else script="test"; fi
  fi
  _node_has_script "$script" || die_pre "package.json has no '${script}' script"
  CI=true _node_run_script "$script" "$@"
}

# _node_static_dir : directory with the built static site (index.html).
_node_static_dir() {
  local d
  if [[ -n "${CICD_STATIC_DIR:-}" ]]; then
    validate_dir CICD_STATIC_DIR "$CICD_STATIC_DIR"
    printf '%s' "$CICD_STATIC_DIR"
    return
  fi
  # Angular >= 17 (dist/<app>/browser), Angular/Vue (dist/<app>), Vite (dist), CRA (build), Next export (out)
  for d in dist/*/browser dist/* dist build out; do
    [[ -f "$d/index.html" ]] && { printf '%s' "$d"; return; }
  done
  return 0
}

tech_node_package() {
  local kind="${PACKAGE_KIND:-auto}"
  tech_node_build "$@"
  if [[ "$kind" == library ]]; then
    mkdir -p "$CICD_ARTIFACTS_DIR"
    local tgz publish_dir="${CICD_NODE_PUBLISH_DIR:-.}"
    validate_dir CICD_NODE_PUBLISH_DIR "$publish_dir"
    tgz="$(npm pack "$(_node_dir_spec "$publish_dir")" --pack-destination "$CICD_ARTIFACTS_DIR" --silent | tail -n1)"
    artifacts_add npm "$CICD_ARTIFACTS_DIR/$tgz"
    return
  fi
  local dir
  dir="$(_node_static_dir)"
  if [[ -n "$dir" ]]; then
    rm -rf "$CICD_ARTIFACTS_DIR/static"
    mkdir -p "$CICD_ARTIFACTS_DIR/static"
    cp -R "$dir/." "$CICD_ARTIFACTS_DIR/static/"
    log_info "Static site packaged from ${dir}/"
    artifacts_add static "$CICD_ARTIFACTS_DIR/static"
  elif [[ "$kind" == static ]]; then
    die "No static output found (index.html). Set CICD_STATIC_DIR."
  else
    log_info "No static output detected; for backend services use 'cicd package docker'."
  fi
}

tech_node_sonar() {
  local -a extra=()
  [[ -f coverage/lcov.info ]] && extra+=("sonar.javascript.lcov.reportPaths=coverage/lcov.info")
  sonar_cli_scan "${extra[@]}"
}

# _node_sbom NAME VERSION [DIR] : CycloneDX SBOM of the runtime dependencies in
# .cicd/artifacts/<name>-<version>.cdx.json (npm sbom, from the lockfile); DIR:
# a package of the workspace rooted here.
_node_sbom() {
  local name="$1" version="$2" dir="${3:-.}" file
  [[ "$(_node_pm)" == npm ]] || die_pre "The SBOM is generated with 'npm sbom', which needs a package-lock.json."
  mkdir -p "$CICD_ARTIFACTS_DIR"
  file="${name#@}"
  file="$CICD_ARTIFACTS_DIR/${file//\//-}-${version}.cdx.json"
  local -a args=(sbom --sbom-format cyclonedx --omit dev --package-lock-only)
  [[ "$dir" == . ]] || args+=(--workspace "$dir")
  log_cmd npm "${args[@]}"
  npm "${args[@]}" > "$file" || die "npm sbom failed for ${name}@${version}."
  artifacts_add sbom "$file"
}

# _node_published URL NPMRC NAME VERSION : true when the registry already has
# NAME@VERSION. npm never accepts a version twice, so a re-run skips it.
_node_published() {
  local out
  out="$(NPM_CONFIG_USERCONFIG="$2" npm view "${3}@${4}" version --registry "$1" 2>/dev/null)" || return 1
  [[ "$(tail -n1 <<< "$out")" == "$4" ]]
}

# _node_dir_spec DIR : DIR as a folder for npm pack and npm publish, which take
# "dist" for a package of the registry and "packages/a" for a GitHub repository.
_node_dir_spec() {
  case "$1" in
    . | /* | ./* | ../*) printf '%s\n' "$1" ;;
    *) printf './%s\n' "$1" ;;
  esac
}

# _node_publish URL TOKEN_VAR [NPM_ARGS...] : npm publish to the registry at URL
# with the token in TOKEN_VAR. Development versions get the dist-tag `dev`, the
# pre-releases of a tag (1.2.0-rc.1) the dist-tag `next`, and a release older
# than the latest one (hotfix of a previous line) the dist-tag
# release-<major>.<minor>, so `latest` keeps pointing to the highest release.
# A version already in the registry is skipped (re-runs of a release).
# NPM_SBOM=true (or CICD_NPM_SBOM) also writes the SBOM of the package. At the
# root of a workspace, every package that is not private, in the order of their
# dependencies (NODE_PUBLISH_SCOPE: the scope their names need).
_node_publish() {
  local url="$1" var="$2" host npmrc version="$CICD_ARTIFACT_VERSION"
  shift 2
  _node_install
  host="${url#https:}"
  npmrc="$(tmp_file .npmrc)"
  # shellcheck disable=SC2016
  printf 'registry=%s\n%s:_authToken=${%s}\n' "$url" "$host" "$var" > "$npmrc"
  if [[ "$(tech_node_version_get)" != "$version" ]]; then
    log_info "Setting package version to ${version} for publication"
    tech_node_version_set "$version"
  fi
  local -a tag=()
  if [[ "$CICD_IS_RELEASE" != true ]]; then
    tag=(--tag "${CICD_NPM_PRERELEASE_TAG:-dev}")
  elif ver_is_prerelease "$version"; then
    tag=(--tag next)
    log_info "${version} is a pre-release: dist-tag next (latest unchanged)"
  elif ! release_is_latest; then
    local -a core
    IFS=. read -ra core <<< "$(ver_core "$version")"
    tag=(--tag "release-${core[0]}.${core[1]:-0}")
    log_info "${version} is older than the latest release: dist-tag ${tag[1]} (latest unchanged)"
  fi
  if _node_declares_workspaces "$PWD" && [[ "$(jq -r '.private // false' package.json)" == true ]]; then
    [[ -z "${CICD_NODE_PUBLISH_DIR:-}" ]] || die_usage "CICD_NODE_PUBLISH_DIR is not supported at the root of a workspace."
    local dir count=0
    local -a dirs=()
    mapfile -t dirs < <(_node_ws_dirs)
    for dir in "${dirs[@]}"; do
      if [[ "$(jq -r '.private // false' "$dir/package.json")" == true ]]; then
        log_info "${dir}: private, not published"
        continue
      fi
      _node_publish_dir "$url" "$npmrc" "$dir" "$version" "${tag[@]}" -- "$@"
      count=$((count + 1))
    done
    ((count > 0)) || die_pre "No package to publish in the workspace (all of them are private)."
    report_set packages "$count"
    return 0
  fi
  local dir="${CICD_NODE_PUBLISH_DIR:-.}"
  if [[ "$dir" != . ]]; then
    validate_regex CICD_NODE_PUBLISH_DIR "$dir" '^[A-Za-z0-9._][A-Za-z0-9._/-]*$' 'a directory of the project'
    [[ "/${dir}/" != */../* ]] || die_usage "CICD_NODE_PUBLISH_DIR must be a directory of the project: ${dir}"
    if [[ ! -f "$dir/package.json" ]]; then
      log_info "Building the package published from ${dir}/"
      tech_node_build
    fi
    validate_file "CICD_NODE_PUBLISH_DIR (${dir}/package.json)" "$dir/package.json"
    if [[ "$(jq -r '.version // empty' "$dir/package.json")" != "$version" ]]; then
      (cd "$dir" && tech_node_version_set "$version")
    fi
    log_info "Publishing ${dir}/"
  fi
  _node_publish_dir "$url" "$npmrc" "$dir" "$version" "${tag[@]}" -- "$@"
}

# _node_publish_dir URL NPMRC DIR VERSION [TAG_ARGS...] -- [NPM_ARGS...] : npm
# publish of the package in DIR, unless the registry already has its version.
_node_publish_dir() {
  local url="$1" npmrc="$2" dir="$3" version="$4" name
  shift 4
  local -a tag=()
  while (($#)) && [[ "$1" != -- ]]; do tag+=("$1"); shift; done
  shift
  name="$(jq -r '.name // empty' "$dir/package.json")"
  require_value "name in ${dir}/package.json" "$name"
  if [[ -n "${NODE_PUBLISH_SCOPE:-}" && "$name" != "$NODE_PUBLISH_SCOPE"* ]]; then
    die_pre "GitHub Packages only accepts npm packages in the scope of the owner: rename '${name}' to '${NODE_PUBLISH_SCOPE}<name>' in ${dir}/package.json."
  fi
  report_set package "${name}@${version}"
  report_set published_version "$version"
  if is_true "${NPM_SBOM:-${CICD_NPM_SBOM:-false}}"; then _node_sbom "$name" "$version" "$dir"; fi
  if _node_published "$url" "$npmrc" "$name" "$version"; then
    log_warn "${name}@${version} is already in ${url}: nothing to publish."
    report_set skipped "already published"
    return 0
  fi
  local -a target=()
  [[ "$dir" == . ]] || target=("$(_node_dir_spec "$dir")")
  NPM_CONFIG_USERCONFIG="$npmrc" run_mut npm publish "${target[@]}" --registry "$url" "${tag[@]}" "$@" "${PUBLISH_EXTRA_ARGS[@]}"
}

tech_node_publish_codeartifact() {
  ca_token
  _node_publish "$(ca_endpoint npm "$1")" CODEARTIFACT_AUTH_TOKEN
}

tech_node_publish_github() {
  NODE_PUBLISH_SCOPE="@${GITHUB_PACKAGES_OWNER,,}/" _node_publish "https://npm.pkg.github.com/" GITHUB_PACKAGES_TOKEN
}

tech_node_publish_npmjs() {
  local -a args=(--access "$NPMJS_ACCESS")
  if [[ "$NPMJS_PROVENANCE" == true ]]; then
    # npmjs only verifies the provenance of public repositories: it refuses the
    # publish of a private one (E422).
    if [[ -n "${GITHUB_EVENT_PATH:-}" && -f "$GITHUB_EVENT_PATH" ]] \
        && [[ "$(jq -r '.repository.private // false' "$GITHUB_EVENT_PATH" 2>/dev/null)" == true ]]; then
      log_warn "Private repository: publishing without --provenance (npmjs only accepts it from public repositories)."
    else
      args+=(--provenance)
    fi
  fi
  _node_publish "https://registry.npmjs.org/" NPM_TOKEN "${args[@]}"
}

# tech_node_install : npm pack of the package (or of the packages of the
# workspace rooted here that are not private) in INSTALL_REPOSITORY/npm.
tech_node_install() {
  local dest="$INSTALL_REPOSITORY/npm" version="$CICD_ARTIFACT_VERSION" dir tgz
  local -a dirs=() usage=()
  _node_install
  if [[ "$(tech_node_version_get)" != "$version" ]]; then tech_node_version_set "$version"; fi
  if _node_declares_workspaces "$PWD" && [[ "$(jq -r '.private // false' package.json)" == true ]]; then
    while IFS= read -r dir; do
      [[ "$(jq -r '.private // false' "$dir/package.json")" == true ]] || dirs+=("$dir")
    done < <(_node_ws_dirs)
    ((${#dirs[@]})) || die_pre "No package to install in the workspace (all of them are private)."
  elif [[ "$(jq -r '.private // false' package.json)" == true ]]; then
    die_pre "The package is private (an application or a frontend): there is nothing to install."
  else
    dir="${CICD_NODE_PUBLISH_DIR:-.}"
    if [[ "$dir" != . && ! -f "$dir/package.json" ]]; then
      log_info "Building the package installed from ${dir}/"
      tech_node_build
    fi
    validate_file "package.json of ${dir}" "$dir/package.json"
    if [[ "$dir" != . && "$(jq -r '.version // empty' "$dir/package.json")" != "$version" ]]; then
      (cd "$dir" && tech_node_version_set "$version")
    fi
    dirs=("$dir")
  fi
  mkdir -p "$dest"
  for dir in "${dirs[@]}"; do
    log_cmd npm pack "$(_node_dir_spec "$dir")" --pack-destination "$dest" "${INSTALL_EXTRA_ARGS[@]}"
    tgz="$(npm pack "$(_node_dir_spec "$dir")" --pack-destination "$dest" --silent "${INSTALL_EXTRA_ARGS[@]}" | tail -n1)" \
      || die "npm pack failed for ${dir}."
    [[ -n "$tgz" ]] || die "npm pack of ${dir} gave no tarball."
    usage+=("npm install ${dest}/${tgz}")
  done
  _install_done "$dest" "${usage[@]}"
}
