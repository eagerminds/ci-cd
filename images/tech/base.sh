#!/usr/bin/env bash
# Base runner: no toolchain. Used for packaging Docker images, publishing and
# deploying (AWS CLI, kubectl, Helm are installed by install-tools.sh).
# Every image brings the Docker CLI; the engine is the one of the machine
# (its socket mounted in the container).
set -Eeuo pipefail
echo "base image: no toolchain to install"
