# shellcheck shell=bash
# Python adapter (pyproject.toml, setup.py, setup.cfg or requirements.txt).
# Tool auto-detected: uv (uv.lock), Poetry (poetry.lock or [tool.poetry]), pip.
# Dependencies are installed in .venv inside the project, so the next steps of
# the job reuse them (the workspace is shared).
#   CICD_PYTHON_COVERAGE   coverage.xml with pytest-cov when installed (default: true)
#   CICD_PACKAGE_SOURCE    source of the application zip (default: .)
#
# Versions: [project].version (or [tool.poetry].version); with a dynamic version
# (setuptools-scm, hatch-vcs...) or none, the git tags. No development suffix in
# the descriptor (like npm). Non-release builds get the PEP 440 version
# <next>.dev<build> (e.g. 1.4.1.dev57), unique per build.

tech_python_detect() { [[ -f pyproject.toml || -f setup.py || -f setup.cfg || -f requirements.txt ]]; }
tech_python_dev_suffix() { echo ""; }

# --- pyproject.toml (no Python needed: the toolkit also runs in other images) --
# _py_toml_get TABLE KEY : string value of KEY in [TABLE].
_py_toml_get() {
  [[ -f pyproject.toml ]] || return 0
  awk -v table="$1" -v key="$2" -v q="'" '
    /^[[:space:]]*\[/ {
      t = $0; sub(/^[[:space:]]*\[+[[:space:]]*/, "", t); sub(/[[:space:]]*\]+[[:space:]]*(#.*)?$/, "", t)
      in_t = (t == table); next
    }
    in_t && match($0, "^[[:space:]]*" key "[[:space:]]*=[[:space:]]*") {
      v = substr($0, RLENGTH + 1); c = substr(v, 1, 1)
      if (c == "\"" || c == q) { v = substr(v, 2); sub(c ".*$", "", v) }
      else { sub(/[[:space:]]*(#.*)?$/, "", v) }
      print v; exit
    }' pyproject.toml
}

# _py_toml_keys TABLE : keys defined in [TABLE].
_py_toml_keys() {
  [[ -f pyproject.toml ]] || return 0
  awk -v table="$1" '
    /^[[:space:]]*\[/ {
      t = $0; sub(/^[[:space:]]*\[+[[:space:]]*/, "", t); sub(/[[:space:]]*\]+[[:space:]]*(#.*)?$/, "", t)
      in_t = (t == table); next
    }
    in_t && match($0, /^[[:space:]]*[A-Za-z0-9_.-]+[[:space:]]*=/) {
      k = $0; sub(/^[[:space:]]*/, "", k); sub(/[[:space:]]*=.*$/, "", k); print k
    }' pyproject.toml
}

_py_toml_has_table() { [[ -f pyproject.toml ]] && grep -qE "^[[:space:]]*\[+[[:space:]]*${1//./\\.}[[:space:]]*\]+" pyproject.toml; }

# _py_version_table : table that holds the version ("project" or "tool.poetry").
_py_version_table() {
  if [[ -n "$(_py_toml_get project version)" ]]; then echo project
  elif [[ -n "$(_py_toml_get tool.poetry version)" ]]; then echo tool.poetry
  fi
}

tech_python_version_source() {
  if [[ -n "$(_py_version_table)" ]]; then echo descriptor; else echo tag; fi
}

# The version of pyproject.toml as SemVer, the versions of ci-cd: a PEP 440
# prerelease (1.2.0.dev3, 1.2.0rc1, 1.2.0b2, 1.2.0a1) is 1.2.0-dev.3, -rc.1,
# -beta.2 or -alpha.1, without the local label (+...).
tech_python_version_get() {
  local v
  v="$(_py_version_raw)"
  [[ -n "$v" ]] && _py_semver "$v"
  return 0
}

# _py_version_raw : the version written in pyproject.toml, as it is.
_py_version_raw() {
  local t
  t="$(_py_version_table)"
  [[ -n "$t" ]] && _py_toml_get "$t" version
  return 0
}

# _py_semver VERSION : VERSION (PEP 440) as SemVer; any other is printed as it is.
_py_semver() {
  local v="${1%%+*}" label
  if [[ "$v" =~ ^([0-9]+\.[0-9]+\.[0-9]+)\.?(dev|rc|c|b|a)([0-9]+)$ ]]; then
    case "${BASH_REMATCH[2]}" in
      dev) label=dev ;;
      rc | c) label=rc ;;
      b) label=beta ;;
      a) label=alpha ;;
    esac
    printf '%s-%s.%s\n' "${BASH_REMATCH[1]}" "$label" "${BASH_REMATCH[3]}"
  else
    printf '%s\n' "$v"
  fi
}

tech_python_version_set() {
  local t tmp
  t="$(_py_version_table)"
  [[ -n "$t" ]] || return 0
  tmp="$(tmp_file .toml)"
  awk -v table="$t" -v ver="$1" '
    /^[[:space:]]*\[/ {
      h = $0; sub(/^[[:space:]]*\[+[[:space:]]*/, "", h); sub(/[[:space:]]*\]+[[:space:]]*(#.*)?$/, "", h)
      in_t = (h == table)
    }
    in_t && !done && match($0, /^[[:space:]]*version[[:space:]]*=/) {
      indent = $0; sub(/[^[:space:]].*$/, "", indent)
      print indent "version = \"" ver "\""; done = 1; next
    }
    { print }' pyproject.toml > "$tmp"
  cat "$tmp" > pyproject.toml
}

# --- tools ---------------------------------------------------------------------
_py_tool() {
  if [[ -f uv.lock ]]; then echo uv
  elif [[ -f poetry.lock ]] || _py_toml_has_table tool.poetry; then echo poetry
  else echo pip
  fi
}

_py_activate() {
  if [[ -d .venv/bin ]]; then
    export VIRTUAL_ENV="$PWD/.venv"
    [[ ":$PATH:" == *":$VIRTUAL_ENV/bin:"* ]] || export PATH="$VIRTUAL_ENV/bin:$PATH"
  fi
}

# _py_pip_install_project : requirements files + the project (editable) with its
# dev/test extras and dependency groups.
_py_pip_install_project() {
  [[ -d .venv ]] || run python3 -m venv .venv
  _py_activate
  local -a args=() extras=() groups=()
  local f k
  for f in requirements.txt requirements-dev.txt requirements-test.txt dev-requirements.txt test-requirements.txt; do
    [[ -f "$f" ]] && args+=(-r "$f")
  done
  if _py_toml_has_table project || [[ -f setup.py || -f setup.cfg ]]; then
    while IFS= read -r k; do
      case "$k" in dev|test|tests) extras+=("$k") ;; esac
    done < <(_py_toml_keys project.optional-dependencies)
    while IFS= read -r k; do
      case "$k" in dev|test|tests) groups+=(--group "$k") ;; esac
    done < <(_py_toml_keys dependency-groups)
    if ((${#extras[@]})); then
      args+=(-e ".[$(IFS=,; echo "${extras[*]}")]")
    else
      args+=(-e .)
    fi
    args+=("${groups[@]}")
  fi
  if ((${#args[@]})); then run python3 -m pip install "${args[@]}"
  else log_warn "No requirements or project metadata: nothing to install"
  fi
}

_py_install() {
  local tool
  tool="$(_py_tool)"
  require_cmd python3
  _py_do_install() {
    case "$tool" in
      uv) if [[ -f uv.lock ]]; then run uv sync --frozen; else run uv sync; fi ;;
      poetry) POETRY_VIRTUALENVS_IN_PROJECT=true run poetry install --no-interaction ;;
      pip) _py_pip_install_project ;;
    esac
  }
  install_once "python-$(file_hash pyproject.toml uv.lock poetry.lock setup.py setup.cfg requirements*.txt)" _py_do_install
  _py_activate
}

tech_python_ca_resolution() {
  local url index
  ca_token
  url="$(ca_endpoint pypi "$CICD_CODEARTIFACT_REPOSITORY")"
  index="https://aws:${CODEARTIFACT_AUTH_TOKEN}@${url#https://}"
  index="${index%/}/simple/"
  export PIP_INDEX_URL="$index" UV_DEFAULT_INDEX="$index" UV_INDEX_URL="$index"
  # Poetry: declare a source named "codeartifact" in pyproject.toml.
  export POETRY_HTTP_BASIC_CODEARTIFACT_USERNAME=aws POETRY_HTTP_BASIC_CODEARTIFACT_PASSWORD="$CODEARTIFACT_AUTH_TOKEN"
}

# --- operations ------------------------------------------------------------------
tech_python_build() {
  _py_install
  # Byte-compiles the sources: catches syntax errors before the tests.
  run python3 -m compileall -q -x '(^|/)(\.venv|\.cicd|\.git|node_modules)(/|$)' "$@" .
}

tech_python_test() {
  _py_install
  if python3 -c 'import pytest' >/dev/null 2>&1; then
    mkdir -p test-results
    local -a args=(-m pytest --junitxml=test-results/junit.xml)
    if is_true "${CICD_PYTHON_COVERAGE:-true}" && python3 -c 'import pytest_cov' >/dev/null 2>&1; then
      args+=(--cov --cov-report=xml:coverage.xml --cov-report=term)
    fi
    run python3 "${args[@]}" "$@"
  else
    log_warn "pytest is not installed: running unittest discovery"
    run python3 -m unittest discover -v "$@"
  fi
}

tech_python_sonar() {
  local -a extra=()
  local pyver
  pyver="$(python3 -c 'import sys; print("%d.%d" % sys.version_info[:2])' 2>/dev/null || true)"
  [[ -n "$pyver" ]] && extra+=("sonar.python.version=${pyver}")
  [[ -f coverage.xml ]] && extra+=("sonar.python.coverage.reportPaths=coverage.xml")
  [[ -f test-results/junit.xml ]] && extra+=("sonar.python.xunit.reportPath=test-results/junit.xml")
  CICD_SONAR_EXCLUSIONS="${CICD_SONAR_EXCLUSIONS:-**/.venv/**,**/__pycache__/**,**/dist/**,**/build/**,**/test-results/**,.cicd/**}" \
    sonar_cli_scan "${extra[@]}"
}

# _py_pep440 VERSION : the artifact version as a PEP 440 version.
_py_pep440() {
  local v="$1"
  if [[ "${CICD_IS_RELEASE:-false}" == true || "$v" != *-* ]]; then printf '%s' "$v"
  elif [[ "$v" =~ ^([0-9]+(\.[0-9]+)*)-dev\.([0-9]+)$ ]]; then printf '%s.dev%s' "${BASH_REMATCH[1]}" "${BASH_REMATCH[3]}"
  else printf '%s.dev0' "${v%%-*}"
  fi
}

# _py_set_build_version : the version of the wheel/sdist of this build.
_py_set_build_version() {
  PYTHON_PACKAGE_VERSION="$(_py_pep440 "$CICD_ARTIFACT_VERSION")"
  if [[ -n "$(_py_version_table)" ]]; then
    if [[ "$(_py_version_raw)" != "$PYTHON_PACKAGE_VERSION" ]]; then
      log_info "Setting the package version to ${PYTHON_PACKAGE_VERSION}"
      tech_python_version_set "$PYTHON_PACKAGE_VERSION"
    fi
  else
    # setuptools-scm, hatch-vcs and pdm-backend read the version from here.
    export SETUPTOOLS_SCM_PRETEND_VERSION="$PYTHON_PACKAGE_VERSION" PDM_BUILD_SCM_VERSION="$PYTHON_PACKAGE_VERSION"
  fi
  report_set package_version "$PYTHON_PACKAGE_VERSION"
}

_py_dist_files() {
  find "${1:-dist}" -maxdepth 1 -type f \( -name '*.whl' -o -name '*.tar.gz' \) 2>/dev/null | sort
}

tech_python_package() {
  local kind="${PACKAGE_KIND:-auto}"
  if [[ "$kind" == auto ]]; then
    if _py_toml_has_table build-system || [[ -f setup.py ]]; then kind=library; else kind=app; fi
  fi
  case "$kind" in
    library) _py_package_library "$@" ;;
    app) _py_package_app "$@" ;;
    *) die_usage "--kind ${kind} is not supported for Python (use library or app)" ;;
  esac
}

# Wheel + sdist (pip install / publish codeartifact).
_py_package_library() {
  _py_set_build_version
  rm -rf dist
  case "$(_py_tool)" in
    uv) run uv build --out-dir dist "$@" ;;
    poetry) run poetry build --no-interaction "$@" ;;
    pip) require_cmd pyproject-build; run pyproject-build --outdir dist "$@" ;;
  esac
  local -a files=()
  mapfile -t files < <(_py_dist_files dist)
  ((${#files[@]})) || die "No wheel or sdist was built in dist/"
  artifacts_add python "${files[@]}"
}

# Application zip: sources + runtime dependencies at the root, as AWS Lambda
# and CodeDeploy expect. --args go to pip (e.g. "--platform manylinux2014_aarch64
# --only-binary=:all:" for an arm64 Lambda built on amd64).
_py_package_app() {
  local src="${CICD_PACKAGE_SOURCE:-.}" stage req out
  validate_dir CICD_PACKAGE_SOURCE "$src"
  stage="$(tmp_dir)"
  local -a ex=(--exclude=./.git --exclude=./.cicd --exclude=./.venv --exclude=./dist --exclude=./build
    --exclude=./tests --exclude=./test-results --exclude=./.pytest_cache --exclude=./coverage.xml
    --exclude=__pycache__ --exclude='*.pyc')
  (cd "$src" && tar "${ex[@]}" -cf - .) | (cd "$stage" && tar -xf -)

  req="$(tmp_file .txt)"
  case "$(_py_tool)" in
    uv) run uv export --frozen --no-dev --no-hashes --no-emit-project --output-file "$req" >&2 ;;
    poetry) run poetry export --without-hashes --format requirements.txt --output "$req" ;;
    pip) if [[ -f "$src/requirements.txt" ]]; then cp "$src/requirements.txt" "$req"; fi ;;
  esac
  if [[ -s "$req" ]]; then
    log_info "Installing the runtime dependencies into the package"
    run python3 -m pip install --no-compile --target "$stage" -r "$req" "$@"
  else
    log_warn "No runtime dependencies found (requirements.txt, uv.lock or poetry.lock)"
  fi
  out="$CICD_ARTIFACTS_DIR/${CTX_REPO_SLUG}-${CICD_ARTIFACT_VERSION}.zip"
  zip_dir "$stage" "$out" '*/__pycache__/*' '*.pyc'
  artifacts_add zip "$out"
}

tech_python_publish_codeartifact() {
  local repo="$1" url
  local -a files=()
  mapfile -t files < <(_py_dist_files "$(relpath "$CICD_ARTIFACTS_DIR")")
  ((${#files[@]})) || die_pre "No wheel or sdist in ${CICD_ARTIFACTS_DIR}. Run 'cicd package' (library) first."
  require_cmd twine
  ca_token
  url="$(ca_endpoint pypi "$repo")"
  TWINE_USERNAME=aws TWINE_PASSWORD="$CODEARTIFACT_AUTH_TOKEN" \
    run_mut twine upload --non-interactive --repository-url "$url" "${files[@]}" "${PUBLISH_EXTRA_ARGS[@]}"
  local f
  for f in "${files[@]}"; do report_set "published.$(basename "$f")" "$url"; done
}

# tech_python_install : wheel and sdist of the library in INSTALL_REPOSITORY/python.
tech_python_install() {
  local dest="$INSTALL_REPOSITORY/python" file
  local -a files=()
  _py_package_library "${INSTALL_EXTRA_ARGS[@]}"
  mapfile -t files < <(_py_dist_files dist)
  mkdir -p "$dest"
  for file in "${files[@]}"; do cp "$file" "$dest/"; done
  _install_done "$dest" "pip install --find-links ${dest} <name>==${PYTHON_PACKAGE_VERSION}"
}
