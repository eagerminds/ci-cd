#!/usr/bin/env bash
# Python runner: pip, uv, Poetry (with the export plugin), build and twine.
# Projects install their dependencies in .venv (created by the toolkit), so
# these tools stay out of the way of the project packages.
set -Eeuo pipefail
export PIP_ROOT_USER_ACTION=ignore PIP_DISABLE_PIP_VERSION_CHECK=1
python3 -m pip install --no-cache-dir --upgrade pip >/dev/null
python3 -m pip install --no-cache-dir uv poetry poetry-plugin-export build twine >/dev/null
python3 --version
uv --version
poetry --version
twine --version
